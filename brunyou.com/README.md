# brunyou.com

Landing estática da brunyou (Agendarium e Match It). O Nginx da VPS serve `public/` direto, sem Node e sem PM2, num site separado do `agendarium.brunyou.com`.

```
public/                     o site (index.html, scripts, fontes, imagens)
deploy/brunyou.com.conf     site do Nginx para brunyou.com e www.brunyou.com
deploy/instalar-na-vps.sh   instalação única, como root, na VPS
deploy/publicar.sh          publicação manual, do seu computador
deploy/verificar.py         checagem usada pelo Actions antes de publicar
```

## Publicação automática (GitHub Actions)

O workflow `.github/workflows/deploy-brunyou-com.yml` roda quando algo em `brunyou.com/` muda:

- **Pull request para `main`:** confere se os arquivos que o `index.html` usa existem e se nada é carregado de sites externos. Também testa a configuração do Nginx numa máquina do GitHub. Não publica.
- **Push na `main`** (ou "Run workflow" na aba Actions): repete a conferência e publica na VPS. O site vai para uma pasta nova em `/var/www/brunyou.com/releases/`, e o link `current` troca de uma vez. Depois o workflow confere que `https://brunyou.com/REVISION` mostra o commit publicado. Ficam guardadas as 5 últimas versões.

### Secrets (Settings → Secrets and variables → Actions)

São os mesmos valores do repositório `AgendadorFull`. Os secrets valem por repositório, então precisam ser cadastrados aqui também:

| Secret        | Valor                                             |
|---------------|---------------------------------------------------|
| `VPS_HOST`    | IP ou domínio da VPS                              |
| `VPS_PORT`    | porta SSH (opcional, padrão 22)                   |
| `VPS_USER`    | `deploy` (opcional, padrão `deploy`)              |
| `VPS_SSH_KEY` | chave privada SSH do usuário `deploy`             |

Este repositório é público. Secrets não ficam visíveis no código nem nos logs, e pull requests vindos de forks não recebem secrets. Ainda assim, uma chave própria para este deploy é mais segura que reaproveitar a do Agendarium. Para criar uma:

```bash
ssh-keygen -t ed25519 -f brunyou-deploy -C "actions brunyou.com" -N ""
ssh-copy-id -i brunyou-deploy.pub deploy@IP_DA_VPS   # ou cole o .pub em ~deploy/.ssh/authorized_keys
```

Cole o conteúdo de `brunyou-deploy` (a chave privada) no secret `VPS_SSH_KEY`.

## Primeira instalação na VPS (uma vez só)

A VPS já tem Nginx com o Agendarium. O instalador foi feito para não derrubar nada:

- não edita arquivos de outros sites; só cria `sites-available/brunyou.com` e o link em `sites-enabled`;
- testa a configuração nova numa **cópia** de `/etc/nginx` antes de tocar no Nginx real;
- faz backup completo de `/etc/nginx` em `/root/brunyou-nginx-backups/`;
- usa `reload`, que troca a configuração sem derrubar conexões, nunca `restart` nem `stop`;
- mede como cada site existente (ex.: `agendarium.brunyou.com`) responde antes e depois do reload e do Certbot. Se algum piorar, restaura o backup e recarrega sozinho;
- para sem mudar nada se outro site já responder por `brunyou.com` ou `www.brunyou.com`, ou se o Nginx atual já estiver com erro.

1. **DNS:** registros A para `@` e `www` apontando para o IP da VPS. Se a VPS tiver IPv6, crie também os AAAA.
2. Na VPS, baixe esta pasta e **primeiro só verifique**. Esse passo não muda nada no servidor:

   ```bash
   git clone --depth 1 https://github.com/brunyou/portifolio-bruno.git /tmp/pb
   sudo bash /tmp/pb/brunyou.com/deploy/instalar-na-vps.sh --verificar
   ```

   Ele mostra os sites que vai proteger e o resultado do teste na cópia.
3. Se estiver tudo ok, instale:

   ```bash
   sudo EMAIL=seu@email.com bash /tmp/pb/brunyou.com/deploy/instalar-na-vps.sh
   ```

   Para deixar o HTTPS para depois, use `SEM_CERTBOT=1`. Se o DNS ainda não apontar para a VPS, o instalador mostra o comando do Certbot para rodar depois.

Para desfazer manualmente:

```bash
sudo rm /etc/nginx/sites-enabled/brunyou.com /etc/nginx/sites-available/brunyou.com
sudo nginx -t && sudo systemctl reload nginx
```

Depois da instalação, cada push na `main` publica sozinho. O deploy só troca arquivos em `/var/www/brunyou.com` e nunca mexe no Nginx.

## Publicação manual

Do seu computador, com `rsync` (Linux, macOS ou WSL):

```bash
./brunyou.com/deploy/publicar.sh deploy@IP_DA_VPS            # porta 22
./brunyou.com/deploy/publicar.sh deploy@IP_DA_VPS --voltar   # volta para a versão anterior
```

## Cache

- `index.html` e `REVISION`: sempre revalidados.
- Scripts e imagens: 1 dia.
- Fontes: 1 ano.

Ao trocar uma imagem ou um script mantendo o nome, quem já visitou pode ver a versão antiga por até um dia. Para valer na hora, mude o nome do arquivo.

## Pendências do conteúdo

- Os botões do Match It apontam para `https://matchit.brunyou.com`, que ainda não existe. Troque em `public/index.html` quando houver o endereço ou o link da loja.
- As telas dos celulares usam nomes e dados fictícios, como diz o rodapé.
