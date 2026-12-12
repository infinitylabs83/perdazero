-- A loja de teste nunca guarda foto, mesmo que o navegador rode uma versão antiga do app.
-- Desfazer: recriar a política sem a linha do id da conta de teste (ver 006).
BEGIN;
DROP POLICY IF EXISTS "fotos_upload_restrito" ON storage.objects;
CREATE POLICY "fotos_upload_restrito" ON storage.objects
  FOR INSERT WITH CHECK (
    bucket_id = 'fotos_perdas'
    AND (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
    AND (storage.foldername(name))[1] <> '00000000-0000-4000-8000-00000000de30'
    AND conta_ativa((storage.foldername(name))[1]::uuid)
  );
COMMIT;
