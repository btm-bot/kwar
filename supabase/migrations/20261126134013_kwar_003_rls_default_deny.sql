/*
# K_War R1a - RLS default-deny & hak akses (Model Data bagian 1b)

1. Ringkasan
   Mengaktifkan Row Level Security di SEMUA tabel public dengan model default-deny:
   tidak ada policy yang memberi akses langsung per tabel. Seluruh baca/tulis aplikasi
   berjalan lewat RPC SECURITY DEFINER (push_bundle, pull_ledger, RPC Pengelola) yang
   memeriksa klaim JWT perangkat atau login Supabase Auth.

2. Keamanan (sesuai Model Data 1b butir 1-5)
   - ENABLE ROW LEVEL SECURITY di semua tabel public + view.
   - REVOKE ALL FROM anon, authenticated, PUBLIC untuk semua tabel dan view,
     termasuk REVOKE UPDATE, DELETE, TRUNCATE audit_logs dari semua peran.
   - Tidak ada GRANT SELECT/INSERT tabel langsung bagi tablet maupun Pengelola;
     tabel hanya dapat disentuh service_role (Edge Function) dan Administrator Teknis.
   - Hak EXECUTE RPC diberikan selektif di migrasi RPC berikutnya.

3. Catatan
   - Migrasi ini sengaja membuat aplikasi klien belum bisa membaca tabel; hal ini
     sesuai dokumen: akses hanya lewat RPC.
*/

DO $$
DECLARE t RECORD;
BEGIN
  FOR t IN
    SELECT table_name FROM information_schema.tables
    WHERE table_schema = 'public' AND table_type = 'BASE TABLE'
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t.table_name);
    EXECUTE format('REVOKE ALL ON public.%I FROM anon, authenticated, PUBLIC', t.table_name);
  END LOOP;

  FOR t IN
    SELECT table_name FROM information_schema.tables
    WHERE table_schema = 'public' AND table_type = 'VIEW'
  LOOP
    EXECUTE format('REVOKE ALL ON public.%I FROM anon, authenticated, PUBLIC', t.table_name);
  END LOOP;
END $$;

REVOKE UPDATE, DELETE, TRUNCATE ON audit_logs FROM anon, authenticated, service_role;
REVOKE UPDATE, DELETE ON processed_bundles FROM anon, authenticated, service_role;
