#!/usr/bin/env python3
"""Confere a landing antes de publicar: arquivos referenciados existem, nada é carregado de fora e o tamanho é razoável."""
from html.parser import HTMLParser
from pathlib import Path
import re
import sys

PUBLICO = Path(__file__).resolve().parent.parent / 'public'
LIMITE_MB = 8
erros = []


class Refs(HTMLParser):
    def __init__(self):
        super().__init__()
        self.refs = []

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        for chave in ('src', 'href'):
            valor = a.get(chave)
            if not valor:
                continue
            if tag == 'link' and a.get('rel') == 'canonical':
                continue
            self.refs.append((tag, valor))


index = PUBLICO / 'index.html'
if not index.is_file():
    sys.exit('public/index.html não existe.')
html = index.read_text(encoding='utf-8')
if not html.lstrip().lower().startswith('<!doctype html>'):
    erros.append('index.html deve começar com <!DOCTYPE html>.')

p = Refs()
p.feed(html)
locais = set()
for tag, ref in p.refs:
    if ref.startswith(('#', 'data:', 'mailto:', 'tel:')):
        continue
    if re.match(r'^https?://', ref):
        if tag in ('script', 'img') or (tag == 'link' and ref.endswith(('.css', '.js'))):
            erros.append(f'Recurso externo em <{tag}>: {ref} (sirva o arquivo de public/).')
        continue
    caminho = (PUBLICO / ref.split('?')[0].split('#')[0]).resolve()
    if PUBLICO not in caminho.parents and caminho != PUBLICO:
        erros.append(f'Caminho fora de public/: {ref}')
    elif not caminho.is_file():
        erros.append(f'Arquivo referenciado não existe: {ref}')
    locais.add(caminho)

for url in re.findall(r'url\(([^)]+)\)', html):
    ref = url.strip('\'" ')
    if ref.startswith(('data:', '#')):
        continue
    if not (PUBLICO / ref).is_file():
        erros.append(f'Arquivo de url() não existe: {ref}')

total = sum(f.stat().st_size for f in PUBLICO.rglob('*') if f.is_file())
if total > LIMITE_MB * 1024 * 1024:
    erros.append(f'public/ tem {total / 1048576:.1f} MB, acima de {LIMITE_MB} MB.')

for oculto in PUBLICO.rglob('.*'):
    erros.append(f'Arquivo oculto em public/: {oculto.relative_to(PUBLICO)}')

if erros:
    print('\n'.join(f'- {e}' for e in dict.fromkeys(erros)))
    sys.exit(1)
print(f'OK: {len(locais)} arquivos referenciados, {total / 1048576:.1f} MB em public/.')
