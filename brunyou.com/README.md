# brunyou.com

Landing estática da brunyou (Agendarium e Match It), servida pelo Nginx da VPS na raiz de `https://brunyou.com/`.

```
public/index.html            a página (vai para https://brunyou.com/)
public/brunyou-site/         scripts, fontes e imagens (vão para https://brunyou.com/brunyou-site/)
deploy/brunyou-landing.conf  trecho do Nginx com as duas rotas da landing
deploy/instalar-na-vps.py    instalação única, como root, na VPS (.sh é só um atalho)
deploy/publicar.sh           publicação manual, do seu computador
deploy/verificar.py          checagem usada pelo Actions antes de publicar
deploy/teste/replica-vps.sh  réplica do Nginx da VPS, só para o CI (nunca rode na VPS)
```

## Como a landing entra no Nginx que já existe

O domínio brunyou.com já está no Nginx da VPS:

- `/etc/nginx/sites-available/brunyou.com` é o site HTTPS de `brunyou.com`, `www.brunyou.com` e `match-it.brunyou.com`. Ele tem `/smartbpo-preview/`, `/smartbpo-preview2/`, `/videos/`, `/images/`, `/match-it/` e `/downloads/`. A raiz `/` respondia 404.
- `/etc/nginx/sites-available/downloads` é o lado HTTP (porta 80) de `brunyou.com` e serve `/downloads/`.

A landing **não cria outro site**. Ela ocupa só duas rotas que estavam livres:

1. `/`: o bloco `location = / { return 404; }` é trocado por `include /etc/nginx/snippets/brunyou-landing.conf;`. A landing aparece só em `brunyou.com` e `www.brunyou.com`; em `match-it.brunyou.com/` a raiz continua 404.
2. `/brunyou-site/`: os arquivos da landing, num prefixo que não esbarra em `/images/`, `/js/` nem no Match It.

Nenhuma outra linha desses arquivos é alterada.

## Primeira instalação na VPS (uma vez só)

Na VPS, como root:

```bash
rm -rf /tmp/pb
git clone --depth 1 https://github.com/brunyou/portifolio-bruno.git /tmp/pb
sudo python3 /tmp/pb/brunyou.com/deploy/instalar-na-vps.py --verificar
```

O `--verificar` **não altera nada**:

- mostra o server de brunyou.com que encontrou e as rotas dele;
- mede todas as rotas existentes, de `brunyou.com`, `www` e `match-it` e dos outros sites;
- testa a mudança numa cópia de `/etc/nginx`.

Se estiver tudo ok, instale:

```bash
sudo python3 /tmp/pb/brunyou.com/deploy/instalar-na-vps.py
```

O instalador:

- **para sem mexer em nada** se:
  - o Nginx atual já falhar no `nginx -t`;
  - não houver exatamente um server HTTPS de brunyou.com com `location = / { return 404; }`;
  - a rota `/brunyou-site/` já existir;
  - algum arquivo com o nome que ele usaria já existir sem ter sido criado por ele;
- faz backup completo de `/etc/nginx` em `/root/brunyou-nginx-backups/`;
- usa `reload`, que troca a configuração sem derrubar conexões, nunca `restart`;
- mede de novo todas as rotas e exige **o mesmo código HTTP** em cada uma. As únicas exceções são a raiz de `brunyou.com` e `www` (404 → 200) e `/brunyou-site/`. Se qualquer outra mudar, regrava os arquivos originais e recarrega.

Pode rodar de novo sem problema: ele reconhece a própria instalação.

**Opcional:** `REDIRECIONAR_HTTP=1` faz `http://brunyou.com/` (só a raiz) redirecionar para HTTPS. `/downloads/` no HTTP continua igual.

Para desfazer:

```bash
sudo tar -xzf /root/brunyou-nginx-backups/<arquivo>.tar.gz -C /etc && sudo nginx -t && sudo systemctl reload nginx
```

## Publicação automática (GitHub Actions)

O workflow `.github/workflows/deploy-brunyou-com.yml` roda quando algo em `brunyou.com/` muda:

- **Pull request para `main`:** confere os arquivos e roda o instalador numa réplica do Nginx da VPS, que tem o server de brunyou.com com smartbpo, match-it e downloads e o Agendarium. Não publica.
- **Push na `main`:** publica na VPS. O site vai para uma pasta nova em `/var/www/brunyou.com/releases/`, e o link `current` troca de uma vez. O workflow confere que `https://brunyou.com/brunyou-site/REVISION` mostra o commit publicado. Ficam as 5 últimas versões.

O deploy só troca arquivos em `/var/www/brunyou.com` e **nunca mexe no Nginx**.

### Secrets (Settings → Secrets and variables → Actions)

| Secret        | Valor                                  |
|---------------|----------------------------------------|
| `VPS_HOST`    | IP ou domínio da VPS                   |
| `VPS_PORT`    | porta SSH (opcional, padrão 22)        |
| `VPS_USER`    | `deploy` (opcional, padrão `deploy`)   |
| `VPS_SSH_KEY` | chave privada SSH do usuário `deploy`  |

Este repositório é público. Secrets não aparecem no código nem nos logs, e pull requests de forks não recebem secrets. Ainda assim, prefira uma chave só para este deploy:

```bash
ssh-keygen -t ed25519 -f brunyou-deploy -C "actions brunyou.com" -N ""
ssh-copy-id -i brunyou-deploy.pub deploy@IP_DA_VPS
```

Cole o conteúdo de `brunyou-deploy` (a chave privada) no secret `VPS_SSH_KEY`.

## Publicação manual

```bash
./brunyou.com/deploy/publicar.sh deploy@IP_DA_VPS            # porta 22
./brunyou.com/deploy/publicar.sh deploy@IP_DA_VPS --voltar   # volta para a versão anterior
```

## Cache

- `index.html` e `REVISION`: sempre revalidados.
- Scripts e imagens: 1 dia.
- Fontes: 1 ano.

## Pendências do conteúdo

- Os botões do Match It apontam para `https://matchit.brunyou.com`, que não existe. O Nginx já responde em `match-it.brunyou.com` (com hífen) e em `brunyou.com/match-it/`. Troque em `public/index.html` pelo endereço certo.
- As telas dos celulares usam nomes e dados fictícios, como diz o rodapé.
