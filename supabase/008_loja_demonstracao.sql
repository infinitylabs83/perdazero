-- Ambiente de teste da landing page: o QR aponta para ?loja=demonstracao.
-- Conta separada das lojas reais, sem usuário dono (ninguém faz login nela).
-- Desfazer: DELETE FROM contas WHERE id = '00000000-0000-4000-8000-00000000de30';
--           (antes, apagar historico, equipe, produtos e lojas dessa conta)
--           SELECT cron.unschedule('limpa-demonstracao');
BEGIN;

INSERT INTO contas (id, nome_rede, plano, trial_expira_em, ativo)
VALUES ('00000000-0000-4000-8000-00000000de30', 'Cozinha de Teste', 'demo', NULL, true);

INSERT INTO lojas (conta_id, nome, slug_acesso)
VALUES ('00000000-0000-4000-8000-00000000de30', 'Loja de Teste', 'demonstracao');

INSERT INTO equipe (conta_id, loja_id, nome, funcao, codigo, avatar)
SELECT '00000000-0000-4000-8000-00000000de30', l.id, v.nome, 'operacional', '', v.avatar
FROM lojas l,
     (VALUES ('Visitante', '🙂'), ('Ana', '👩‍🍳'), ('Bruno', '👨‍🍳')) AS v(nome, avatar)
WHERE l.slug_acesso = 'demonstracao';

INSERT INTO produtos (conta_id, nome, icone, custo, unidade)
SELECT '00000000-0000-4000-8000-00000000de30', v.nome, v.icone, v.custo, v.unidade
FROM (VALUES
  ('Arroz cozido',    '🍚',  4.00, 'kg'),
  ('Carne (acém)',    '🥩', 42.00, 'kg'),
  ('Frango',          '🍗', 18.00, 'kg'),
  ('Tomate',          '🍅',  7.00, 'kg'),
  ('Alface',          '🥬', 12.00, 'kg'),
  ('Pão de forma',    '🍞',  9.80, 'un')
) AS v(nome, icone, custo, unidade);

-- apaga os registros de teste todo dia às 03h de Brasília (06h UTC)
CREATE EXTENSION IF NOT EXISTS pg_cron;
SELECT cron.schedule(
  'limpa-demonstracao',
  '0 6 * * *',
  $$DELETE FROM public.historico WHERE conta_id = '00000000-0000-4000-8000-00000000de30'$$
);

COMMIT;
