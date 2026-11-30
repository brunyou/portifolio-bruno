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

1. **DNS:** registros A para `@` e `www` apontando para o IP da VPS. Se a VPS tiver IPv6, crie também os registros AAAA.
2. Na VPS, como root, com este repositório clonado ou só a pasta `brunyou.com/` enviada por `scp`:

   ```bash
   sudo EMAIL=seu@email.com bash brunyou.com/deploy/instalar-na-vps.sh
   ```

   O instalador:
   - para sem mexer em nada se já existir outro site do Nginx respondendo por brunyou.com;
   - cria `/var/www/brunyou.com` para o usuário `deploy`;
   - instala o site no Nginx e só recarrega depois que `nginx -t` passa; se o teste falhar, volta ao estado anterior;
   - se o DNS já apontar para a VPS, ativa o HTTPS com o Certbot.

Depois disso, cada push na `main` publica sozinho.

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
