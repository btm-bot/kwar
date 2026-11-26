/*
# K_War R1a - Skema tabel (Model Data bagian 1)

1. Ringkasan
   Membuat semua tabel inti aplikasi kasir K_War sesuai dokumen Model Data v2.4.

2. Tabel baru
   - devices, members, cash_drawers, drawer_sessions, cash_movements (indeks unik (kind, ref_id)),
     consignors, products, stock_movements, purchase_invoices + items, consignment_settlements,
     customers + customer_debt_ledger, qr_approval_requests, transactions + transaction_items,
     debt_payments, store_settings, audit_logs, processed_bundles, sync_rejections,
     push_subscriptions, ai_usage, stock_adjustments, transaction_returns + items,
     cash_transfers, pairing_tokens, ops_heartbeats.
   - View v_consignment_payable dengan security_invoker = true.

3. Keamanan
   - Kolom saldo hanya cache; sumber kebenaran di tabel pergerakan.
   - RLS dan grants menyusul di migrasi berikutnya (Model Data bagian 1b).
*/

CREATE TABLE devices (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    device_code VARCHAR(20) NOT NULL UNIQUE,
    device_name VARCHAR(100) NOT NULL,
    device_role VARCHAR(20) NOT NULL CHECK (device_role IN ('hp_manager','tablet_cashier')),
    install_id UUID NOT NULL UNIQUE,
    auth_user_id UUID UNIQUE,
    secret_hash TEXT,
    is_active BOOLEAN NOT NULL DEFAULT true,
    registered_at TIMESTAMPTZ DEFAULT NOW(),
    last_seen_at TIMESTAMPTZ,
    revoked_at TIMESTAMPTZ
);

CREATE TABLE members (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    nickname VARCHAR(50) NOT NULL,
    photo_r2_path TEXT,
    role VARCHAR(30) NOT NULL CHECK (role IN ('owner','trusted_family','regular_staff')),
    drawer_access VARCHAR(20) NOT NULL CHECK (drawer_access IN ('shared_only','individual_only','both_flexible')),
    auth_user_id UUID UNIQUE,
    approval_public_key TEXT,
    simple_mode BOOLEAN NOT NULL DEFAULT false,
    is_active BOOLEAN DEFAULT true,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE cash_drawers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    drawer_type VARCHAR(20) NOT NULL CHECK (drawer_type IN ('shared','individual','reserve')),
    drawer_name VARCHAR(50) NOT NULL,
    assigned_member_id UUID REFERENCES members(id),
    current_cash_balance NUMERIC(15,2) NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    CHECK ((drawer_type = 'individual') = (assigned_member_id IS NOT NULL))
);

CREATE TABLE drawer_sessions (
    id UUID PRIMARY KEY,
    drawer_id UUID NOT NULL REFERENCES cash_drawers(id),
    member_id UUID NOT NULL REFERENCES members(id),
    device_id UUID NOT NULL REFERENCES devices(id),
    opened_at TIMESTAMPTZ NOT NULL,
    opening_balance NUMERIC(15,2) NOT NULL,
    closed_at TIMESTAMPTZ,
    closing_balance_system NUMERIC(15,2),
    closing_balance_actual NUMERIC(15,2),
    cash_denominations JSONB,
    difference_amount NUMERIC(15,2),
    is_difference_reviewed BOOLEAN DEFAULT false,
    status VARCHAR(20) DEFAULT 'open' CHECK (status IN ('open','closed')),
    expected_opening NUMERIC(15,2),
    declared_counts JSONB,
    is_complete BOOLEAN NOT NULL DEFAULT false,
    review_flags TEXT[] NOT NULL DEFAULT '{}',
    force_closed_by_member_id UUID REFERENCES members(id)
);

CREATE TABLE cash_movements (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    drawer_id UUID NOT NULL REFERENCES cash_drawers(id),
    session_id UUID REFERENCES drawer_sessions(id),
    amount NUMERIC(15,2) NOT NULL,
    kind VARCHAR(30) NOT NULL CHECK (kind IN
        ('opening','sale_cash','debt_payment','purchase_payment','consignment_payment','void_refund','adjustment',
         'transfer_out','transfer_in')),
    ref_id UUID,
    device_id UUID REFERENCES devices(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX ux_cash_mv_ref ON cash_movements(kind, ref_id) WHERE ref_id IS NOT NULL;

CREATE TABLE consignors (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name VARCHAR(100) NOT NULL,
    phone VARCHAR(30),
    created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE products (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    barcode VARCHAR(50) UNIQUE,
    box_barcode VARCHAR(50) UNIQUE,
    name VARCHAR(150) NOT NULL,
    category VARCHAR(50),
    unit VARCHAR(20) DEFAULT 'pcs',
    product_kind VARCHAR(20) NOT NULL DEFAULT 'regular'
        CHECK (product_kind IN ('regular','bulk','refill','consignment','open_price')),
    consignor_id UUID REFERENCES consignors(id),
    cost_price_hpp NUMERIC(15,2) NOT NULL DEFAULT 0,
    selling_price NUMERIC(15,2) NOT NULL DEFAULT 0,
    box_selling_price NUMERIC(15,2),
    box_conversion_qty NUMERIC(10,2),
    bundle_qty INT,
    bundle_price NUMERIC(15,2),
    stock_qty NUMERIC(12,2) NOT NULL DEFAULT 0,
    empty_stock_qty NUMERIC(12,2) NOT NULL DEFAULT 0,
    min_stock_alert NUMERIC(12,2) DEFAULT 5,
    critical_stock_alert NUMERIC(12,2) DEFAULT 2,
    track_expiry BOOLEAN NOT NULL DEFAULT false,
    is_change_item BOOLEAN NOT NULL DEFAULT false,
    last_opname_at TIMESTAMPTZ,
    favorite_order SMALLINT CHECK (favorite_order BETWEEN 1 AND 8),
    nearest_expiry DATE,
    has_price_hike_indicator BOOLEAN DEFAULT false,
    image_r2_path TEXT,
    deleted_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE stock_movements (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    product_id UUID NOT NULL REFERENCES products(id),
    qty_delta NUMERIC(12,2) NOT NULL,
    empty_qty_delta NUMERIC(12,2) NOT NULL DEFAULT 0,
    reason VARCHAR(30) NOT NULL CHECK (reason IN
        ('sale','void_return','purchase_receive','purchase_reverse','consignment_in','consignment_return',
         'damaged','expired','personal_use','opname')),
    ref_type VARCHAR(30),
    ref_id UUID,
    device_id UUID REFERENCES devices(id),
    applied_to_cache BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE purchase_invoices (
    id UUID PRIMARY KEY,
    invoice_number VARCHAR(100),
    supplier_name VARCHAR(100),
    received_by_member_id UUID NOT NULL REFERENCES members(id),
    confirmed_by_member_id UUID REFERENCES members(id),
    session_id UUID REFERENCES drawer_sessions(id),
    total_amount NUMERIC(15,2) NOT NULL DEFAULT 0,
    paid_from_drawer_id UUID REFERENCES cash_drawers(id),
    paid_from_drawer_amount NUMERIC(15,2) DEFAULT 0,
    paid_from_reserve_amount NUMERIC(15,2) DEFAULT 0,
    invoice_photo_r2_path TEXT,
    status VARCHAR(30) DEFAULT 'pending_confirmation' CHECK (status IN ('pending_confirmation','confirmed','rejected')),
    created_at TIMESTAMPTZ NOT NULL,
    confirmed_at TIMESTAMPTZ
);

CREATE TABLE purchase_invoice_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    invoice_id UUID NOT NULL REFERENCES purchase_invoices(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES products(id),
    received_qty NUMERIC(12,2) NOT NULL,
    invoice_qty NUMERIC(12,2),
    empty_returned_qty NUMERIC(12,2) DEFAULT 0,
    expiry_date DATE,
    purchase_price_per_unit NUMERIC(15,2)
);

CREATE TABLE consignment_settlements (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    consignor_id UUID NOT NULL REFERENCES consignors(id),
    amount NUMERIC(15,2) NOT NULL,
    paid_from_drawer_id UUID REFERENCES cash_drawers(id),
    settled_by_member_id UUID NOT NULL REFERENCES members(id),
    settled_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE customers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name VARCHAR(100) NOT NULL,
    phone VARCHAR(30),
    address TEXT,
    credit_limit NUMERIC(15,2) NOT NULL DEFAULT 0,
    created_by_member_id UUID REFERENCES members(id),
    current_debt NUMERIC(15,2) NOT NULL DEFAULT 0,
    deleted_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE customer_debt_ledger (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    customer_id UUID NOT NULL REFERENCES customers(id),
    delta NUMERIC(15,2) NOT NULL,
    kind VARCHAR(20) NOT NULL CHECK (kind IN ('sale_debt','payment','void_reversal','adjustment')),
    ref_id UUID,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE qr_approval_requests (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    device_id UUID NOT NULL REFERENCES devices(id),
    requested_by_member_id UUID NOT NULL REFERENCES members(id),
    request_type VARCHAR(30) NOT NULL CHECK (request_type IN ('DEBT_OVERLIMIT','DAMAGED_STOCK','PERSONAL_USE','VOID_LATE')),
    qr_token VARCHAR(64) UNIQUE NOT NULL,
    payload JSONB NOT NULL,
    payload_hash CHAR(64) NOT NULL,
    status VARCHAR(20) DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected','expired')),
    approved_by_member_id UUID REFERENCES members(id),
    proof JSONB,
    consumed_at TIMESTAMPTZ,
    consumed_ref UUID,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    responded_at TIMESTAMPTZ,
    expires_at TIMESTAMPTZ DEFAULT (NOW() + INTERVAL '5 minutes')
);

CREATE TABLE transactions (
    id UUID PRIMARY KEY,
    device_id UUID NOT NULL REFERENCES devices(id),
    member_id UUID NOT NULL REFERENCES members(id),
    drawer_id UUID NOT NULL REFERENCES cash_drawers(id),
    session_id UUID NOT NULL REFERENCES drawer_sessions(id),
    customer_id UUID REFERENCES customers(id),
    invoice_no VARCHAR(50) NOT NULL,
    subtotal NUMERIC(15,2) NOT NULL,
    rounding_adj NUMERIC(10,2) DEFAULT 0,
    total_final NUMERIC(15,2) NOT NULL,
    payment_type VARCHAR(20) NOT NULL CHECK (payment_type IN
        ('cash_full','debt_full','split_cash_debt','qris_static','personal_use')),
    cash_tendered NUMERIC(15,2) DEFAULT 0,
    cash_change NUMERIC(15,2) DEFAULT 0,
    debt_amount NUMERIC(15,2) DEFAULT 0,
    qris_confirmed_at TIMESTAMPTZ,
    approval_request_id UUID REFERENCES qr_approval_requests(id),
    review_flags TEXT[] NOT NULL DEFAULT '{}',
    review_status VARCHAR(10) NOT NULL DEFAULT 'none' CHECK (review_status IN ('none','open','reviewed')),
    reviewed_by_member_id UUID REFERENCES members(id),
    reviewed_at TIMESTAMPTZ,
    status VARCHAR(20) DEFAULT 'completed' CHECK (status IN ('completed','voided','returned')),
    void_reason VARCHAR(30) CHECK (void_reason IN ('salah_tekan','pembeli_batal','barang_dikembalikan')),
    voided_at TIMESTAMPTZ,
    voided_by_member_id UUID REFERENCES members(id),
    void_approval_request_id UUID REFERENCES qr_approval_requests(id),
    created_at TIMESTAMPTZ NOT NULL,
    synced_at TIMESTAMPTZ DEFAULT NOW(),
    UNIQUE (device_id, invoice_no),
    CHECK (total_final = subtotal + rounding_adj)
);

CREATE TABLE transaction_items (
    id UUID PRIMARY KEY,
    transaction_id UUID NOT NULL REFERENCES transactions(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES products(id),
    custom_name VARCHAR(150),
    qty NUMERIC(10,2) NOT NULL,
    selling_price_unit NUMERIC(15,2) NOT NULL,
    cost_price_unit NUMERIC(15,2) NOT NULL,
    is_box_sale BOOLEAN DEFAULT false,
    exchange_empty BOOLEAN DEFAULT false,
    subtotal NUMERIC(15,2) NOT NULL
);

CREATE TABLE debt_payments (
    id UUID PRIMARY KEY,
    customer_id UUID NOT NULL REFERENCES customers(id),
    member_id UUID NOT NULL REFERENCES members(id),
    drawer_id UUID NOT NULL REFERENCES cash_drawers(id),
    session_id UUID NOT NULL REFERENCES drawer_sessions(id),
    amount_paid NUMERIC(15,2) NOT NULL,
    payment_date TIMESTAMPTZ NOT NULL,
    synced_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE store_settings (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_name VARCHAR(100) NOT NULL DEFAULT 'Warung Sembako K_War',
    store_address TEXT,
    store_phone VARCHAR(30),
    timezone VARCHAR(40) NOT NULL DEFAULT 'Asia/Pontianak',
    qris_image_r2_url TEXT,
    receipt_footer_text TEXT DEFAULT 'Terima kasih atas kunjungan Anda',
    ai_features_enabled BOOLEAN NOT NULL DEFAULT false,
    voice_order_enabled BOOLEAN NOT NULL DEFAULT false,
    smart_insight_enabled BOOLEAN NOT NULL DEFAULT true,
    allow_remote_approval BOOLEAN NOT NULL DEFAULT true,
    expiry_alert_days INT NOT NULL DEFAULT 30,
    rounding_unit INT NOT NULL DEFAULT 100 CHECK (rounding_unit IN (0,100,500)),
    local_retention_days INT NOT NULL DEFAULT 3,
    shift_max_hours INT NOT NULL DEFAULT 16,
    void_alert_per_shift INT NOT NULL DEFAULT 3,
    cash_diff_alert_amount NUMERIC(15,2) NOT NULL DEFAULT 20000,
    price_hike_alert_pct INT NOT NULL DEFAULT 10,
    confirm_change_over NUMERIC(15,2) NOT NULL DEFAULT 100000,
    confirm_qty_over INT NOT NULL DEFAULT 20,
    confirm_price_over NUMERIC(15,2) NOT NULL DEFAULT 500000,
    confirm_total_over NUMERIC(15,2) NOT NULL DEFAULT 1000000,
    help_phone VARCHAR(30),
    updated_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE audit_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    event_type VARCHAR(50) NOT NULL,
    member_id UUID REFERENCES members(id),
    device_id UUID REFERENCES devices(id),
    actor_kind VARCHAR(10) NOT NULL DEFAULT 'member' CHECK (actor_kind IN ('member','system','admin')),
    source VARCHAR(10) NOT NULL DEFAULT 'server' CHECK (source IN ('server','device')),
    reason TEXT NOT NULL,
    reference_id UUID,
    metadata JSONB,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE processed_bundles (
    client_bundle_id UUID PRIMARY KEY,
    device_id UUID NOT NULL REFERENCES devices(id),
    result JSONB NOT NULL,
    processed_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE sync_rejections (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    device_id UUID NOT NULL REFERENCES devices(id),
    client_bundle_id UUID,
    item_type VARCHAR(30) NOT NULL,
    item_id UUID,
    code VARCHAR(40) NOT NULL,
    payload JSONB NOT NULL,
    status VARCHAR(20) DEFAULT 'open' CHECK (status IN ('open','resolved','discarded')),
    resolved_by_member_id UUID REFERENCES members(id),
    resolved_at TIMESTAMPTZ,
    resolution_note TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE push_subscriptions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    member_id UUID NOT NULL REFERENCES members(id),
    endpoint TEXT NOT NULL UNIQUE,
    keys JSONB NOT NULL,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE ai_usage (
    day DATE PRIMARY KEY,
    request_count INT NOT NULL DEFAULT 0
);

CREATE TABLE stock_adjustments (
    id UUID PRIMARY KEY,
    product_id UUID NOT NULL REFERENCES products(id),
    qty NUMERIC(12,2) NOT NULL CHECK (qty > 0),
    reason VARCHAR(30) NOT NULL CHECK (reason IN ('damaged','expired')),
    member_id UUID NOT NULL REFERENCES members(id),
    device_id UUID NOT NULL REFERENCES devices(id),
    approval_request_id UUID REFERENCES qr_approval_requests(id),
    created_at TIMESTAMPTZ NOT NULL
);

CREATE TABLE transaction_returns (
    id UUID PRIMARY KEY,
    transaction_id UUID NOT NULL REFERENCES transactions(id),
    reason VARCHAR(30) NOT NULL DEFAULT 'barang_dikembalikan',
    returned_by_member_id UUID NOT NULL REFERENCES members(id),
    session_id UUID REFERENCES drawer_sessions(id),
    approval_request_id UUID REFERENCES qr_approval_requests(id),
    refund_cash NUMERIC(15,2) NOT NULL DEFAULT 0,
    reversed_debt NUMERIC(15,2) NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ NOT NULL
);

CREATE TABLE transaction_return_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    return_id UUID NOT NULL REFERENCES transaction_returns(id) ON DELETE CASCADE,
    transaction_item_id UUID NOT NULL REFERENCES transaction_items(id),
    qty NUMERIC(10,2) NOT NULL CHECK (qty > 0),
    refund_amount NUMERIC(15,2) NOT NULL
);

CREATE TABLE cash_transfers (
    id UUID PRIMARY KEY,
    from_drawer_id UUID NOT NULL REFERENCES cash_drawers(id),
    to_drawer_id UUID NOT NULL REFERENCES cash_drawers(id),
    amount NUMERIC(15,2) NOT NULL CHECK (amount > 0),
    created_by_member_id UUID NOT NULL REFERENCES members(id),
    session_id UUID REFERENCES drawer_sessions(id),
    device_id UUID REFERENCES devices(id),
    status VARCHAR(20) NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','confirmed','rejected')),
    confirmed_by_member_id UUID REFERENCES members(id),
    created_at TIMESTAMPTZ NOT NULL,
    confirmed_at TIMESTAMPTZ,
    CHECK (from_drawer_id <> to_drawer_id)
);

CREATE UNIQUE INDEX ux_fav_order ON products(favorite_order) WHERE favorite_order IS NOT NULL AND deleted_at IS NULL;
CREATE UNIQUE INDEX ux_tx_approval     ON transactions(approval_request_id)      WHERE approval_request_id IS NOT NULL;
CREATE UNIQUE INDEX ux_tx_void_appr    ON transactions(void_approval_request_id) WHERE void_approval_request_id IS NOT NULL;
CREATE UNIQUE INDEX ux_return_approval ON transaction_returns(approval_request_id) WHERE approval_request_id IS NOT NULL;
CREATE UNIQUE INDEX ux_adj_approval    ON stock_adjustments(approval_request_id) WHERE approval_request_id IS NOT NULL;

CREATE TABLE pairing_tokens (
    token_hash CHAR(64) PRIMARY KEY,
    device_role VARCHAR(20) NOT NULL CHECK (device_role IN ('hp_manager','tablet_cashier')),
    created_by_member_id UUID NOT NULL REFERENCES members(id),
    expires_at TIMESTAMPTZ NOT NULL DEFAULT (NOW() + INTERVAL '10 minutes'),
    used_at TIMESTAMPTZ
);

CREATE TABLE ops_heartbeats (
    job TEXT PRIMARY KEY,
    last_ok_at TIMESTAMPTZ,
    last_status TEXT,
    max_age_hours INT NOT NULL DEFAULT 36
);

CREATE VIEW v_consignment_payable WITH (security_invoker = true) AS
SELECT c.id AS consignor_id, c.name,
       COALESCE(s.sold_cost,0) - COALESCE(r.returned_cost,0) - COALESCE(p.paid,0) AS payable
FROM consignors c
LEFT JOIN (SELECT pr.consignor_id, SUM(ti.qty * ti.cost_price_unit) AS sold_cost
           FROM transaction_items ti
           JOIN transactions t ON t.id = ti.transaction_id AND t.status IN ('completed','returned')
           JOIN products pr ON pr.id = ti.product_id
           WHERE pr.consignor_id IS NOT NULL GROUP BY pr.consignor_id) s ON s.consignor_id = c.id
LEFT JOIN (SELECT pr.consignor_id, SUM(tri.qty * ti.cost_price_unit) AS returned_cost
           FROM transaction_return_items tri
           JOIN transaction_items ti ON ti.id = tri.transaction_item_id
           JOIN transactions t ON t.id = ti.transaction_id AND t.status IN ('completed','returned')
           JOIN products pr ON pr.id = ti.product_id
           WHERE pr.consignor_id IS NOT NULL GROUP BY pr.consignor_id) r ON r.consignor_id = c.id
LEFT JOIN (SELECT consignor_id, SUM(amount) AS paid FROM consignment_settlements GROUP BY consignor_id) p
       ON p.consignor_id = c.id;
