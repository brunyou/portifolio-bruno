#!/usr/bin/env python3
"""Coloca a landing na raiz de brunyou.com, dentro do server HTTPS que já existe na VPS.

    sudo python3 brunyou.com/deploy/instalar-na-vps.py --verificar   # só testa; não muda nada
    sudo python3 brunyou.com/deploy/instalar-na-vps.py

O que muda no Nginx (e só isso):
  - cria /etc/nginx/snippets/brunyou-landing.conf;
  - no server de brunyou.com, troca o bloco "location = / { return 404; }" por um include desse snippet.
Opcional (REDIRECIONAR_HTTP=1): no server da porta 80 de brunyou.com, a raiz "/" passa a redirecionar para HTTPS.

Garantias: testa numa cópia de /etc/nginx antes de tocar no real; faz backup completo; usa reload (nunca restart);
mede todas as rotas existentes antes e depois e exige o MESMO código HTTP em cada uma, exceto a raiz de
brunyou.com/www (404 -> 200) e /brunyou-site/; qualquer diferença desfaz tudo e recarrega.
"""
import datetime
import os
import pwd
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path

AQUI = Path(__file__).resolve().parent
PUBLICO = AQUI.parent / 'public'
SNIPPET_ORIGEM = AQUI / 'brunyou-landing.conf'
SNIPPET = Path('/etc/nginx/snippets/brunyou-landing.conf')
INCLUDE = 'include /etc/nginx/snippets/brunyou-landing.conf;'
MARCA = '# brunyou-landing: gerenciado por'
BASE = Path('/var/www/brunyou.com')
BACKUPS = Path('/root/brunyou-nginx-backups')
DOMINIOS_LANDING = {'brunyou.com', 'www.brunyou.com'}
DONO = os.environ.get('DONO', 'deploy')
SO_VERIFICAR = '--verificar' in sys.argv
REDIRECIONAR_HTTP = os.environ.get('REDIRECIONAR_HTTP') == '1'


class Erro(Exception):
    pass


def passo(texto):
    print(f'\n== {texto}', flush=True)


def rodar(args, **kw):
    return subprocess.run(args, text=True, capture_output=True, **kw)


# ---------------------------------------------------------------- leitura do Nginx
def sem_comentarios(texto):
    """Troca comentários por espaços, mantendo as posições (para editar o texto original depois)."""
    saida, i, aspas = list(texto), 0, None
    while i < len(texto):
        c = texto[i]
        if aspas:
            if c == '\\':
                i += 2
                continue
            if c == aspas:
                aspas = None
        elif c in '"\'':
            aspas = c
        elif c == '#':
            j = texto.find('\n', i)
            j = len(texto) if j < 0 else j
            for k in range(i, j):
                saida[k] = ' '
            i = j
            continue
        i += 1
    return ''.join(saida)


def fecha_chave(limpo, abre):
    nivel = 0
    for i in range(abre, len(limpo)):
        if limpo[i] == '{':
            nivel += 1
        elif limpo[i] == '}':
            nivel -= 1
            if nivel == 0:
                return i
    raise Erro('chaves desbalanceadas na configuração do Nginx')


def blocos(limpo, nome, ini=0, fim=None):
    """Blocos diretos (sem aninhamento) chamados `nome` entre ini e fim. Devolve (início, abre, fecha, argumentos)."""
    fim = len(limpo) if fim is None else fim
    padrao = re.compile(r'(?<![\w$])' + nome + r'\b([^{;]*)\{')
    i, achados = ini, []
    while True:
        m = padrao.search(limpo, i, fim)
        if not m:
            return achados
        nivel = limpo[ini:m.start()].count('{') - limpo[ini:m.start()].count('}')
        abre = m.end() - 1
        fecha = fecha_chave(limpo, abre)
        if nivel == 0:
            achados.append((m.start(), abre, fecha, m.group(1).strip()))
        i = fecha + 1 if nivel == 0 else m.end()


def diretivas(limpo, nome, ini, fim):
    """Diretivas simples no nível direto do bloco (ini, fim)."""
    saida, nivel, i = [], 0, ini
    padrao = re.compile(r'(?<![\w$])' + nome + r'\s+([^;{]*);')
    while i < fim:
        c = limpo[i]
        if c == '{':
            nivel += 1
        elif c == '}':
            nivel -= 1
        elif nivel == 0:
            m = padrao.match(limpo, i)
            if m and (i == ini or not (limpo[i - 1].isalnum() or limpo[i - 1] == '_')):
                saida.append((m.start(), m.end(), m.group(1).split()))
                i = m.end()
                continue
        i += 1
    return saida


def ler_servers():
    servers = []
    arquivos = sorted(Path('/etc/nginx/sites-enabled').glob('*')) + sorted(Path('/etc/nginx/conf.d').glob('*.conf'))
    for ativo in arquivos:
        if not ativo.is_file():
            continue
        real = ativo.resolve()
        texto = real.read_text(errors='replace')
        limpo = sem_comentarios(texto)
        for ini, abre, fecha, _ in blocos(limpo, 'server'):
            nomes = [n for _, _, v in diretivas(limpo, 'server_name', abre + 1, fecha) for n in v]
            listens = [' '.join(v) for _, _, v in diretivas(limpo, 'listen', abre + 1, fecha)]
            includes = [v[0] for _, _, v in diretivas(limpo, 'include', abre + 1, fecha) if v]
            locs = []
            for li, la, lf, arg in blocos(limpo, 'location', abre + 1, fecha):
                corpo = ' '.join(limpo[la + 1:lf].split())
                locs.append({'ini': li, 'fim': lf + 1, 'arg': arg, 'corpo': corpo})
            servers.append({'ativo': ativo, 'real': real, 'texto': texto, 'ini': ini, 'abre': abre, 'fecha': fecha,
                            'nomes': nomes, 'listens': listens, 'includes': includes, 'locs': locs,
                            'ssl': any('443' in l or 'ssl' in l for l in listens)})
    return servers


def caminhos_de_location(arg):
    partes = arg.split()
    if not partes or partes[0] in ('~', '~*') or partes[-1].startswith('@'):
        return []
    caminho = partes[-1]
    return [caminho] if caminho.startswith('/') else []


# ---------------------------------------------------------------- medição
def medir(host, caminho, esquema):
    if esquema == 'http':
        args = ['curl', '--noproxy', '*', '-s', '-o', '/dev/null', '-w', '%{http_code}', '--max-time', '8', '-H', f'Host: {host}',
                f'http://127.0.0.1{caminho}']
    else:
        args = ['curl', '--noproxy', '*', '-sk', '-o', '/dev/null', '-w', '%{http_code}', '--max-time', '8', '--resolve',
                f'{host}:443:127.0.0.1', f'https://{host}{caminho}']
    return rodar(args).stdout.strip() or '000'


def montar_checagens(servers, alvo, http80):
    checagens = set()
    nomes_alvo = [n for n in alvo['nomes'] if n != '_' and '*' not in n and '~' not in n]
    caminhos = {'/', '/brunyou-site/', '/brunyou-site/REVISION'}
    for loc in alvo['locs']:
        caminhos.update(caminhos_de_location(loc['arg']))
    limpo_alvo = sem_comentarios(alvo['texto'])
    for _, _, v in diretivas(limpo_alvo, 'rewrite', alvo['abre'] + 1, alvo['fecha']):
        m = re.fullmatch(r'\^(/[\w./-]*)\$?', v[0]) if v else None
        if m:
            caminhos.add(m.group(1))
    for inc in alvo['includes']:
        for arq in sorted(Path('/').glob(inc.lstrip('/'))) if '*' in inc else [Path(inc)]:
            if arq.is_file() and arq != SNIPPET:
                limpo = sem_comentarios(arq.read_text(errors='replace'))
                for _, _, _, arg in blocos(limpo, 'location'):
                    caminhos.update(caminhos_de_location(arg))
    for h in nomes_alvo:
        for c in caminhos:
            checagens.add((h, c, 'https'))
    if http80:
        for h in [n for n in http80['nomes'] if '*' not in n and n != '_']:
            for c in caminhos:
                checagens.add((h, c, 'http'))
    for s in servers:
        for n in s['nomes']:
            if n in ('_', 'localhost') or '*' in n or '~' in n or n in nomes_alvo:
                continue
            checagens.add((n, '/', 'https' if s['ssl'] else 'http'))
    return sorted(checagens)


def mudanca_esperada(host, caminho, esquema):
    if caminho.startswith('/brunyou-site/'):
        return True
    if caminho == '/' and host in DOMINIOS_LANDING and esquema == 'https':
        return True
    if REDIRECIONAR_HTTP and caminho == '/' and host in DOMINIOS_LANDING and esquema == 'http':
        return True
    return False


# ---------------------------------------------------------------- edição
def editar(alvo, http80, texto_alvo, texto_http80):
    """Devolve os textos novos do arquivo do server HTTPS (e do server da porta 80, se for o caso)."""
    novo_alvo = texto_alvo
    if INCLUDE not in sem_comentarios(texto_alvo):
        raiz = [l for l in alvo['locs'] if l['arg'] == '= /']
        if len(raiz) != 1 or raiz[0]['corpo'] != 'return 404;':
            raise Erro('no server de brunyou.com, esperava exatamente um "location = / { return 404; }". '
                       f'Encontrei: {[l["arg"] + " { " + l["corpo"] + " }" for l in raiz] or "nenhum"}. Nada foi alterado.')
        r = raiz[0]
        novo_alvo = (texto_alvo[:r['ini']] + INCLUDE + '  # brunyou-landing (antes: location = / { return 404; })'
                     + texto_alvo[r['fim']:])
    novo_http80 = texto_http80
    if REDIRECIONAR_HTTP and http80 is not None:
        if not any(l['arg'] == '= /' for l in http80['locs']):
            linha = '\n    location = / { return 301 https://$host$request_uri; }  # brunyou-landing\n'
            novo_http80 = texto_http80[:http80['abre'] + 1] + linha + texto_http80[http80['abre'] + 1:]
    return novo_alvo, novo_http80


def copiar_etc_nginx(destino):
    shutil.copytree('/etc/nginx', destino, symlinks=False, dirs_exist_ok=True)
    for arq in Path(destino).rglob('*'):
        if arq.is_file():
            try:
                t = arq.read_text()
            except UnicodeDecodeError:
                continue
            if '/etc/nginx' in t:
                arq.write_text(t.replace('/etc/nginx', destino))


def na_copia(caminho, copia):
    return Path(copia) / Path(caminho).relative_to('/etc/nginx')


def nginx_ok(conf=None):
    args = ['nginx', '-t'] + (['-c', conf] if conf else [])
    r = rodar(args)
    return r.returncode == 0, (r.stderr + r.stdout).strip()


def recarregar():
    if rodar(['systemctl', 'reload', 'nginx']).returncode != 0:
        subprocess.run(['nginx', '-s', 'reload'], check=True)
    time.sleep(2)


# ---------------------------------------------------------------- principal
def main():
    if os.geteuid() != 0:
        raise Erro('rode como root (sudo).')
    for prog in ('nginx', 'curl'):
        if not shutil.which(prog):
            raise Erro(f'{prog} não encontrado.')
    if not (PUBLICO / 'index.html').is_file() or not SNIPPET_ORIGEM.is_file():
        raise Erro('pasta incompleta: faltam public/index.html ou deploy/brunyou-landing.conf.')
    try:
        dono = pwd.getpwnam(DONO)
    except KeyError:
        raise Erro(f"usuário '{DONO}' não existe. Rode com DONO=seu_usuario.")

    passo('Conferindo o Nginx atual')
    ok, saida = nginx_ok()
    if not ok:
        raise Erro('o Nginx atual já falha no "nginx -t". Corrija antes; nada foi alterado.\n' + saida)
    if rodar(['pgrep', '-x', 'nginx']).returncode != 0:
        raise Erro('o Nginx não está rodando; nada foi alterado.')
    if not re.search(r'^\s*include\s+/etc/nginx/sites-enabled/\*', Path('/etc/nginx/nginx.conf').read_text(), re.M):
        raise Erro('o nginx.conf não inclui /etc/nginx/sites-enabled/*. Nada foi alterado.')
    if SNIPPET.exists() and MARCA not in SNIPPET.read_text():
        raise Erro(f'{SNIPPET} já existe e não foi criado por este instalador. Nada foi alterado.')

    servers = ler_servers()
    com_brunyou = [s for s in servers if 'brunyou.com' in s['nomes']]
    alvos = [s for s in com_brunyou if s['ssl']]
    if len(alvos) != 1:
        raise Erro(f'esperava exatamente um server HTTPS com "server_name ... brunyou.com", achei {len(alvos)}: '
                   f'{[str(s["ativo"]) for s in alvos]}. Nada foi alterado.')
    alvo = alvos[0]
    http80s = [s for s in com_brunyou if not s['ssl']]
    http80 = http80s[0] if len(http80s) == 1 else None
    print(f'Server HTTPS de brunyou.com: {alvo["ativo"]} -> {alvo["real"]}')
    print(f'  nomes: {" ".join(alvo["nomes"])}')
    print(f'  rotas: {", ".join(l["arg"] for l in alvo["locs"])}; includes: {", ".join(alvo["includes"]) or "nenhum"}')
    if http80:
        print(f'Server HTTP (porta 80) de brunyou.com: {http80["ativo"]} -> {http80["real"]}')

    for s in servers:
        for l in s['locs']:
            if any(c.startswith('/brunyou-site') for c in caminhos_de_location(l['arg'])):
                raise Erro(f'{s["ativo"]} já usa a rota {l["arg"]}. Nada foi alterado.')
    if BASE.exists() and not (BASE / 'releases').is_dir():
        raise Erro(f'{BASE} já existe e não foi criado por este instalador. Nada foi alterado.')

    checagens = montar_checagens(servers, alvo, http80)
    passo(f'Medindo {len(checagens)} rotas antes da mudança')
    antes = {c: medir(*c) for c in checagens}
    for (h, c, e), cod in antes.items():
        print(f'  {cod}  {e}://{h}{c}')

    passo('Testando a mudança numa cópia de /etc/nginx (o Nginx real não é tocado)')
    novo_alvo, novo_http80 = editar(alvo, http80, alvo['texto'], http80['texto'] if http80 else '')
    if novo_alvo == alvo['texto']:
        print('O include da landing já está no server de brunyou.com (instalação anterior).')
    with tempfile.TemporaryDirectory(prefix='brunyou-nginx-teste-') as copia:
        copiar_etc_nginx(copia)
        (Path(copia) / 'snippets').mkdir(exist_ok=True)
        (Path(copia) / 'snippets/brunyou-landing.conf').write_text(SNIPPET_ORIGEM.read_text())
        na_copia(alvo['ativo'], copia).write_text(novo_alvo.replace('/etc/nginx', copia))
        if http80 and novo_http80 != http80['texto']:
            na_copia(http80['ativo'], copia).write_text(novo_http80.replace('/etc/nginx', copia))
        ok, saida = nginx_ok(str(Path(copia) / 'nginx.conf'))
        print('  ' + saida.replace('\n', '\n  '))
        if not ok:
            raise Erro('a configuração nova não passou no teste da cópia. Nada foi alterado.')

    if SO_VERIFICAR:
        passo('Modo --verificar: nada foi alterado no servidor.')
        print(f'A instalação vai:\n  criar {SNIPPET}')
        if novo_alvo != alvo['texto']:
            print(f'  em {alvo["real"]}: trocar "location = / {{ return 404; }}" por "{INCLUDE}"')
        if http80 and novo_http80 != http80['texto']:
            print(f'  em {http80["real"]}: adicionar redirecionamento de http://brunyou.com/ para HTTPS')
        print(f'  criar {BASE} (dono {DONO}) com a primeira versão do site')
        print('  rodar "systemctl reload nginx" e medir de novo todas as rotas acima')
        print('Só devem mudar: https://brunyou.com/ e https://www.brunyou.com/ (404 -> 200) e /brunyou-site/.')
        return

    passo('Backup de /etc/nginx')
    BACKUPS.mkdir(mode=0o700, exist_ok=True)
    backup = BACKUPS / f'etc-nginx-{datetime.datetime.now():%Y%m%d-%H%M%S}.tar.gz'
    with tarfile.open(backup, 'w:gz') as tar:
        tar.add('/etc/nginx', arcname='nginx')
    print(f'Backup: {backup}')

    originais = {alvo['real']: alvo['texto']}
    if http80:
        originais[http80['real']] = http80['texto']
    snippet_anterior = SNIPPET.read_text() if SNIPPET.exists() else None

    def desfazer(motivo):
        print(f'\nDesfazendo ({motivo}): regravando os arquivos originais...', file=sys.stderr)
        for arq, texto in originais.items():
            arq.write_text(texto)
        if snippet_anterior is None:
            SNIPPET.unlink(missing_ok=True)
        else:
            SNIPPET.write_text(snippet_anterior)
        if nginx_ok()[0]:
            recarregar()
            print('Configuração anterior restaurada e recarregada.', file=sys.stderr)
        else:
            print(f'ATENÇÃO: nginx -t ainda falha. Restaure o backup: tar -xzf {backup} -C /etc', file=sys.stderr)

    passo('Pasta do site')
    for d in (BASE, BASE / 'releases'):
        d.mkdir(mode=0o755, exist_ok=True)
        os.chown(d, dono.pw_uid, dono.pw_gid)
    if not (BASE / 'current').exists():
        primeira = BASE / 'releases' / f'{datetime.datetime.now(datetime.timezone.utc):%Y%m%d-%H%M%S}-inicial'
        shutil.copytree(PUBLICO, primeira)
        (primeira / 'brunyou-site' / 'REVISION').write_text('inicial\n')
        for raiz, dirs, arqs in os.walk(primeira):
            os.chown(raiz, dono.pw_uid, dono.pw_gid)
            os.chmod(raiz, 0o755)
            for a in arqs:
                p = os.path.join(raiz, a)
                os.chown(p, dono.pw_uid, dono.pw_gid)
                os.chmod(p, 0o644)
        os.symlink(primeira, BASE / 'current')
        os.lchown(BASE / 'current', dono.pw_uid, dono.pw_gid)
        print(f'Primeira versão em {primeira}')
    else:
        print(f'{BASE}/current já existe; mantido.')

    passo('Aplicando no Nginx real (reload, sem derrubar conexões)')
    try:
        SNIPPET.parent.mkdir(exist_ok=True)
        SNIPPET.write_text(SNIPPET_ORIGEM.read_text())
        if novo_alvo != alvo['texto']:
            alvo['real'].write_text(novo_alvo)
        if http80 and novo_http80 != http80['texto']:
            http80['real'].write_text(novo_http80)
        ok, saida = nginx_ok()
        if not ok:
            desfazer('nginx -t falhou')
            raise Erro('nginx -t falhou no servidor real:\n' + saida)
        recarregar()
    except Erro:
        raise
    except Exception as e:
        desfazer(str(e))
        raise Erro(f'falha ao aplicar: {e}')

    passo('Medindo de novo')
    problemas = []
    for c in checagens:
        depois = medir(*c)
        h, cam, esq = c
        esperado = mudanca_esperada(h, cam, esq)
        marca = 'ok' if (depois == antes[c] or esperado) else 'MUDOU'
        print(f'  {marca:5} {antes[c]} -> {depois}  {esq}://{h}{cam}')
        if marca == 'MUDOU':
            problemas.append(f'{esq}://{h}{cam}: {antes[c]} -> {depois}')
    raiz = medir('brunyou.com', '/', 'https')
    if raiz != '200':
        problemas.append(f'https://brunyou.com/ respondeu {raiz} em vez de 200')
    if problemas:
        desfazer('rota existente mudou')
        raise Erro('algo mudou além da raiz de brunyou.com; tudo foi desfeito:\n  ' + '\n  '.join(problemas))

    passo('Pronto')
    print('https://brunyou.com/ mostra a landing; todas as outras rotas responderam igual a antes.')
    print(f'Backup de /etc/nginx: {backup}')
    print(f'Para desfazer: sudo tar -xzf {backup} -C /etc && sudo nginx -t && sudo systemctl reload nginx')


if __name__ == '__main__':
    try:
        main()
    except Erro as e:
        print(f'\nERRO: {e}', file=sys.stderr)
        sys.exit(1)
