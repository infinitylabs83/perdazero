-- 1) hora do registro pelo QR em horário de Brasília
-- 2) códigos de convite de uso único (cadastro fechado)
-- 3) lista de espera
-- Desfazer o cadastro fechado: update config_app set cadastro_exige_convite = false;
BEGIN;

CREATE OR REPLACE FUNCTION public.qr_registrar_perda_hora() RETURNS text
LANGUAGE sql STABLE AS $$ SELECT 'Hoje, ' || to_char(now() AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI') $$;

DO $mig$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef(oid) INTO d FROM pg_proc
   WHERE proname = 'qr_registrar_perda' AND pronamespace = 'public'::regnamespace;
  d := replace(d, $a$'Hoje, ' || to_char(now(), 'HH24:MI')$a$, $b$public.qr_registrar_perda_hora()$b$);
  IF position('qr_registrar_perda_hora' in d) = 0 THEN RAISE EXCEPTION 'trecho da hora nao encontrado'; END IF;
  EXECUTE d;
END $mig$;

CREATE TABLE public.config_app (
  id int PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  cadastro_exige_convite boolean NOT NULL DEFAULT true,
  dias_gratis_padrao int NOT NULL DEFAULT 90
);
INSERT INTO public.config_app DEFAULT VALUES;

CREATE TABLE public.convites (
  codigo text PRIMARY KEY,
  para_quem text,
  email_destino text,
  dias_gratis int NOT NULL DEFAULT 90,
  criado_em timestamptz NOT NULL DEFAULT now(),
  usado_em timestamptz,
  usado_por uuid,
  email_usado text,
  conta_id uuid REFERENCES public.contas(id) ON DELETE SET NULL
);

CREATE TABLE public.lista_espera (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nome text NOT NULL CHECK (length(nome) BETWEEN 2 AND 80),
  whatsapp text NOT NULL CHECK (length(whatsapp) BETWEEN 10 AND 13),
  origem text,
  criado_em timestamptz NOT NULL DEFAULT now()
);

-- sem políticas: ninguém lê ou grava direto, só as funções abaixo
ALTER TABLE public.config_app   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.convites     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.lista_espera ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION public.gerar_convites(qtd int, p_para_quem text DEFAULT NULL, p_dias int DEFAULT 90, p_email text DEFAULT NULL)
RETURNS SETOF text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions AS $$
DECLARE alfabeto constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; c text; b bytea; i int; n int := 0;
BEGIN
  WHILE n < qtd LOOP
    b := gen_random_bytes(8); c := '';
    FOR i IN 0..7 LOOP c := c || substr(alfabeto, 1 + (get_byte(b, i) % length(alfabeto)), 1); END LOOP;
    c := 'PZ-' || substr(c,1,4) || '-' || substr(c,5,4);
    INSERT INTO convites (codigo, para_quem, dias_gratis, email_destino)
    VALUES (c, p_para_quem, p_dias, p_email) ON CONFLICT DO NOTHING;
    IF FOUND THEN n := n + 1; RETURN NEXT c; END IF;
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION public.gerar_convites(int,text,int,text) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.convite_disponivel(p_codigo text, p_email text)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE r convites%ROWTYPE;
BEGIN
  IF NOT (SELECT cadastro_exige_convite FROM config_app WHERE id = 1) THEN RETURN 'ok'; END IF;
  SELECT * INTO r FROM convites WHERE codigo = upper(regexp_replace(coalesce(p_codigo,''), '\s', '', 'g'));
  IF NOT FOUND THEN RETURN 'inexistente'; END IF;
  IF r.usado_em IS NOT NULL THEN RETURN 'usado'; END IF;
  IF r.email_destino IS NOT NULL AND lower(r.email_destino) <> lower(coalesce(p_email,'')) THEN RETURN 'outro_email'; END IF;
  RETURN 'ok';
END $$;
GRANT EXECUTE ON FUNCTION public.convite_disponivel(text,text) TO anon, authenticated;

CREATE FUNCTION public.entrar_lista_espera(p_nome text, p_whatsapp text, p_origem text DEFAULT NULL, p_isca text DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE z text := regexp_replace(coalesce(p_whatsapp,''), '\D', '', 'g'); n text := btrim(coalesce(p_nome,''));
BEGIN
  IF coalesce(p_isca,'') <> '' THEN RETURN true; END IF;
  IF length(n) < 2 OR length(n) > 80 OR length(z) < 10 OR length(z) > 13 THEN RETURN false; END IF;
  IF EXISTS (SELECT 1 FROM lista_espera WHERE whatsapp = z AND criado_em > now() - interval '24 hours') THEN RETURN true; END IF;
  INSERT INTO lista_espera (nome, whatsapp, origem) VALUES (n, z, left(p_origem, 60));
  RETURN true;
END $$;
GRANT EXECUTE ON FUNCTION public.entrar_lista_espera(text,text,text,text) TO anon, authenticated;

-- o código é "queimado" aqui, no servidor, junto com a criação da conta
CREATE OR REPLACE FUNCTION public.handle_novo_usuario()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  nova_conta_id uuid; cfg config_app%ROWTYPE; v_codigo text; v_dias int;
BEGIN
  SELECT * INTO cfg FROM config_app WHERE id = 1;
  v_dias := cfg.dias_gratis_padrao;
  v_codigo := upper(regexp_replace(coalesce(NEW.raw_user_meta_data->>'convite',''), '\s', '', 'g'));

  IF cfg.cadastro_exige_convite THEN
    UPDATE convites SET usado_em = now(), usado_por = NEW.id, email_usado = NEW.email
     WHERE codigo = v_codigo AND usado_em IS NULL
       AND (email_destino IS NULL OR lower(email_destino) = lower(NEW.email))
    RETURNING dias_gratis INTO v_dias;
    IF NOT FOUND THEN RAISE EXCEPTION 'CONVITE_INVALIDO'; END IF;
  END IF;

  INSERT INTO contas (nome_rede, plano, trial_expira_em, criado_em)
  VALUES (coalesce(NEW.raw_user_meta_data->>'nome_rede', split_part(NEW.email,'@',1)),
          'trial', now() + make_interval(days => v_dias), now())
  RETURNING id INTO nova_conta_id;

  UPDATE convites SET conta_id = nova_conta_id WHERE codigo = v_codigo AND usado_por = NEW.id;

  INSERT INTO perfis (id, conta_id, nome, funcao, avatar)
  VALUES (NEW.id, nova_conta_id,
          coalesce(NEW.raw_user_meta_data->>'nome', split_part(NEW.email,'@',1)), 'admin', '👔');
  RETURN NEW;
END $$;

ALTER TABLE public.contas ALTER COLUMN trial_expira_em SET DEFAULT (now() + interval '90 days');

COMMIT;
