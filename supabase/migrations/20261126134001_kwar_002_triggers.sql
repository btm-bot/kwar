/*
# K_War R1a - Trigger & aturan server (Model Data bagian 1, "Trigger & aturan server")

1. Ringkasan
   Membuat trigger server yang menjaga konsistensi saldo dan aturan dokumen:
   - updated_at otomatis pada products, customers, members, store_settings.
   - AFTER INSERT stock_movements: memperbarui products.stock_qty/empty_stock_qty
     hanya bila applied_to_cache = true (server mengisi false bila created_at <
     last_opname_at dan reason bukan opname). Menyimpan nearest_expiry (min lama/baru)
     untuk produk track_expiry; mengosongkannya bila stok <= 0.
   - AFTER INSERT cash_movements: memperbarui cash_drawers.current_cash_balance.
   - AFTER INSERT customer_debt_ledger: memperbarui customers.current_debt.
   - Trigger devices: perubahan is_active/revoked_at mengisi revoked_at dan menulis
     audit_logs (actor_kind 'admin' bila tanpa identitas anggota); bila is_active
     menjadi false pada hp_manager, sesi login auth terikat dihapus.

2. Keamanan
   - Fungsi trigger SECURITY DEFINER dengan search_path dikunci (public, temp).
   - Tidak ada perubahan hak akses di migrasi ini.
*/

CREATE OR REPLACE FUNCTION trg_touch_updated_at() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  NEW.updated_at := NOW();
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS products_touch ON products;
CREATE TRIGGER products_touch BEFORE UPDATE ON products
FOR EACH ROW EXECUTE FUNCTION trg_touch_updated_at();

DROP TRIGGER IF EXISTS customers_touch ON customers;
CREATE TRIGGER customers_touch BEFORE UPDATE ON customers
FOR EACH ROW EXECUTE FUNCTION trg_touch_updated_at();

DROP TRIGGER IF EXISTS members_touch ON members;
CREATE TRIGGER members_touch BEFORE UPDATE ON members
FOR EACH ROW EXECUTE FUNCTION trg_touch_updated_at();

DROP TRIGGER IF EXISTS store_settings_touch ON store_settings;
CREATE TRIGGER store_settings_touch BEFORE UPDATE ON store_settings
FOR EACH ROW EXECUTE FUNCTION trg_touch_updated_at();

CREATE OR REPLACE function trg_stock_movement_ins() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  pr RECORD;
BEGIN
  IF NEW.applied_to_cache THEN
    UPDATE products SET
      stock_qty = stock_qty + NEW.qty_delta,
      empty_stock_qty = empty_stock_qty + NEW.empty_qty_delta
    WHERE id = NEW.product_id;
  END IF;

  SELECT * INTO pr FROM products WHERE id = NEW.product_id;
  IF pr.track_expiry THEN
    IF pr.stock_qty <= 0 THEN
      UPDATE products SET nearest_expiry = NULL WHERE id = NEW.product_id;
    ELSIF NEW.reason = 'purchase_receive' AND NEW.qty_delta > 0 THEN
      UPDATE products SET nearest_expiry =
        CASE
          WHEN COALESCE(pr.stock_qty - NEW.qty_delta, 0) > 0 AND pr.nearest_expiry IS NOT NULL
            THEN LEAST(pr.nearest_expiry, (SELECT expiry_date FROM purchase_invoice_items
                                           WHERE invoice_id = NEW.ref_id AND product_id = NEW.product_id
                                           ORDER BY expiry_date NULLS LAST LIMIT 1))
          ELSE (SELECT expiry_date FROM purchase_invoice_items
                WHERE invoice_id = NEW.ref_id AND product_id = NEW.product_id
                ORDER BY expiry_date NULLS LAST LIMIT 1)
        END
      WHERE id = NEW.product_id;
    END IF;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS stock_movements_ins ON stock_movements;
CREATE TRIGGER stock_movements_ins AFTER INSERT ON stock_movements
FOR EACH ROW EXECUTE FUNCTION trg_stock_movement_ins();

CREATE OR REPLACE FUNCTION trg_cash_movement_ins() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE cash_drawers
  SET current_cash_balance = current_cash_balance + NEW.amount
  WHERE id = NEW.drawer_id;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS cash_movements_ins ON cash_movements;
CREATE TRIGGER cash_movements_ins AFTER INSERT ON cash_movements
FOR EACH ROW EXECUTE FUNCTION trg_cash_movement_ins();

CREATE OR REPLACE FUNCTION trg_debt_ledger_ins() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE customers
  SET current_debt = current_debt + NEW.delta
  WHERE id = NEW.customer_id;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS debt_ledger_ins ON customer_debt_ledger;
CREATE TRIGGER debt_ledger_ins AFTER INSERT ON customer_debt_ledger
FOR EACH ROW EXECUTE FUNCTION trg_debt_ledger_ins();

CREATE OR REPLACE FUNCTION trg_devices_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.is_active = false AND TG_OP = 'UPDATE' THEN
    NEW.revoked_at := COALESCE(NEW.revoked_at, NOW());
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.is_active = true AND NEW.is_active = false THEN
    INSERT INTO audit_logs (event_type, member_id, actor_kind, source, reason, reference_id, metadata)
    VALUES ('DEVICE_REVOKED',
            NULL,
            CASE WHEN NEW.auth_user_id IS NULL AND OLD.auth_user_id IS NULL THEN 'admin' ELSE 'admin' END,
            'server',
            'Perangkat dinonaktifkan' ||
              CASE WHEN NEW.revoked_at IS DISTINCT FROM OLD.revoked_at THEN '' ELSE '' END,
            NEW.id,
            jsonb_build_object('device_code', NEW.device_code, 'device_role', NEW.device_role));

    IF NEW.device_role = 'hp_manager' AND NEW.auth_user_id IS NOT NULL THEN
      DELETE FROM auth.sessions WHERE user_id = NEW.auth_user_id;
    END IF;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS devices_change ON devices;
CREATE TRIGGER devices_change BEFORE UPDATE ON devices
FOR EACH ROW EXECUTE FUNCTION trg_devices_change();
