#!/usr/bin/env bash
# Aplica a configuracao SYSGA no fonte do cliente RustDesk.
# Rodar DENTRO do clone do fork (git bash no Windows ou bash no Linux):
#     bash aplicar-config-sysga.sh
#
# Clone obrigatoriamente com submodulos:
#     git clone --recurse-submodules https://github.com/<SUA-CONTA>/rustdesk.git
#
# Cada troca exige que a ancora apareca EXATAMENTE uma vez; aborta se nao.
set -euo pipefail

# Valores vindos do ambiente (Secrets do GitHub) — assim o repositorio pode ser
# PUBLICO sem conter nenhum dado da SYSGA. Se nao vierem, o script aborta.
HOST="${SYSGA_RD_HOST:-}"
KEY="${SYSGA_RD_KEY:-}"
PORT_ID="${SYSGA_RD_PORT_ID:-}"
PORT_RELAY="${SYSGA_RD_PORT_RELAY:-}"
API="${SYSGA_RD_API:-}"
PERFIL="${SYSGA_RD_PERFIL:-tecnico}"   # cliente | tecnico

faltando=""
for v in SYSGA_RD_HOST SYSGA_RD_KEY SYSGA_RD_PORT_ID SYSGA_RD_PORT_RELAY SYSGA_RD_API; do
  [ -z "${!v:-}" ] && faltando="$faltando $v"
done
if [ -n "$faltando" ]; then
  echo "ABORTADO: variaveis ausentes:$faltando"
  echo
  echo "No CI, defina os Secrets do repositorio e passe-os no passo do workflow."
  echo "Localmente, exporte antes de rodar, por exemplo:"
  echo "  export SYSGA_RD_HOST=remoto.sysga.com.br"
  echo "  export SYSGA_RD_PORT_ID=31116"
  echo "  export SYSGA_RD_PORT_RELAY=31117"
  echo "  export SYSGA_RD_API=https://remoto.sysga.com.br"
  echo "  export SYSGA_RD_KEY=<chave publica do servidor>"
  exit 2
fi

echo "=== configuracao recebida ==="
echo "  host       : $HOST"
echo "  portas     : $PORT_ID / $PORT_RELAY"
echo "  api        : $API"
echo "  chave      : ${KEY:0:8}... (${#KEY} chars)"
echo "  PERFIL     : $PERFIL"
case "$PERFIL" in cliente|tecnico) ;; *) echo "ABORTADO: perfil invalido '$PERFIL' (use cliente ou tecnico)"; exit 2;; esac

CFG="libs/hbb_common/src/config.rs"
COMMON="src/common.rs"

[ -f "$CFG" ]    || { echo "ERRO: $CFG nao existe. O submodulo foi clonado? (--recurse-submodules)"; exit 1; }
[ -f "$COMMON" ] || { echo "ERRO: $COMMON nao existe. Voce esta na raiz do clone?"; exit 1; }

trocar() {  # arquivo, velho, novo, rotulo
  local f="$1" velho="$2" novo="$3" rot="$4"
  local n
  n=$(grep -cF "$velho" "$f" || true)
  if [ "$n" != "1" ]; then
    echo "ABORTADO [$rot]: ancora aparece $n vez(es) em $f"
    echo "  procurado: $velho"
    exit 1
  fi
  python3 - "$f" "$velho" "$novo" <<'PY'
import sys
f,velho,novo=sys.argv[1],sys.argv[2],sys.argv[3]
s=open(f,encoding="utf-8").read()
open(f,"w",encoding="utf-8").write(s.replace(velho,novo,1))
PY
  echo "  ok  $rot"
}

echo "=== libs/hbb_common/src/config.rs ==="
trocar "$CFG" \
  'pub const RENDEZVOUS_SERVERS: &[&str] = &["rs-ny.rustdesk.com"];' \
  "pub const RENDEZVOUS_SERVERS: &[&str] = &[\"$HOST\"];" \
  "servidor de rendezvous"

trocar "$CFG" \
  'pub const RS_PUB_KEY: &str = "OeVuKk5nlHiXp+APNn0Y3pC1Iwpwn44JGqrQCsWqmBw=";' \
  "pub const RS_PUB_KEY: &str = \"$KEY\";" \
  "chave publica do servidor"

trocar "$CFG" \
  'pub const RENDEZVOUS_PORT: i32 = 21116;' \
  "pub const RENDEZVOUS_PORT: i32 = $PORT_ID;" \
  "porta do hbbs"

trocar "$CFG" \
  'pub const RELAY_PORT: i32 = 21117;' \
  "pub const RELAY_PORT: i32 = $PORT_RELAY;" \
  "porta do hbbr"

echo "=== src/common.rs ==="
trocar "$COMMON" \
  '    "https://admin.rustdesk.com".to_owned()' \
  "    \"$API\".to_owned()" \
  "api-server padrao"

# --- OVERWRITE_SETTINGS: FORCA a configuracao sobre qualquer config salva ---
# Sem isto, as constantes trocadas acima sao apenas PADRAO: uma maquina que ja
# teve RustDesk tem config em %APPDATA% que vence o padrao. O caminho oficial
# (read_custom_client) exige blob ASSINADO pela RustDesk -- por isso o gerador
# de cliente e exclusivo do Pro. Em fork, preenchemos a tabela direto no init.
if grep -q "SYSGA_FORCA_CONFIG" "$COMMON"; then
  echo "  --  OVERWRITE_SETTINGS ja aplicado"
else
  python3 - "$COMMON" "$HOST" "$PORT_ID" "$PORT_RELAY" "$KEY" "$API" <<'PYEOF'
import sys
arq, host, pid, prelay, key, api = sys.argv[1:7]
s = open(arq, encoding="utf-8").read()
anc = "pub fn global_init() -> bool {\n"
if s.count(anc) != 1:
    sys.exit("ABORTADO: global_init com %d ocorrencias" % s.count(anc))
bloco = (
    '    // SYSGA_FORCA_CONFIG: impoe o servidor da SYSGA sobre qualquer config\n'
    '    // existente em %%APPDATA%%, e trava os campos na tela de Rede.\n'
    '    {\n'
    '        let mut o = config::OVERWRITE_SETTINGS.write().unwrap();\n'
    '        o.insert("custom-rendezvous-server".to_owned(), "%s:%s".to_owned());\n'
    '        o.insert("relay-server".to_owned(), "%s:%s".to_owned());\n'
    '        o.insert("key".to_owned(), "%s".to_owned());\n'
    '        o.insert("api-server".to_owned(), "%s".to_owned());\n'
    '    }\n'
) % (host, pid, host, prelay, key, api)
open(arq, "w", encoding="utf-8").write(s.replace(anc, anc + bloco, 1))
print("  ok  OVERWRITE_SETTINGS injetado em global_init")
PYEOF
fi

# --- HARD_SETTINGS: travas do perfil (QuickSupport para o cliente) ---
if grep -q "SYSGA_TRAVAS" "$COMMON"; then
  echo "  --  HARD_SETTINGS ja aplicado"
else
  python3 - "$COMMON" "$PERFIL" <<'PYEOF2'
import sys
arq, perfil = sys.argv[1], sys.argv[2]
s = open(arq, encoding="utf-8").read()
anc = "    // SYSGA_FORCA_CONFIG"
if s.count(anc) != 1:
    sys.exit("ABORTADO: marcador SYSGA_FORCA_CONFIG nao encontrado")

if perfil == "cliente":
    # QuickSupport: so RECEBE suporte. Sem instalar, sem conectar, sem conta,
    # sem catalogo, sem configuracoes.
    travas = [("conn-type", "incoming"), ("disable-settings", "Y"),
              ("disable-ab", "Y"), ("disable-account", "Y"),
              ("disable-installation", "Y")]
else:
    travas = []   # tecnico: instala, faz login, conecta

linhas = ['    // SYSGA_TRAVAS (perfil: %s)\n' % perfil]
if travas:
    linhas.append('    {\n')
    linhas.append('        let mut h = config::HARD_SETTINGS.write().unwrap();\n')
    for k, v in travas:
        linhas.append('        h.insert("%s".to_owned(), "%s".to_owned());\n' % (k, v))
    linhas.append('    }\n')
if perfil == "tecnico":
    # Esconde "Servidor ID/Relay" em Configuracoes > Rede. A tela le por
    # get_builtin_option, entao tem de ser BUILTIN_SETTINGS (nao HARD/OVERWRITE).
    linhas.append('    // SYSGA_ESCONDE_SERVIDOR\n')
    linhas.append('    config::BUILTIN_SETTINGS.write().unwrap().insert("hide-server-settings".to_owned(), "Y".to_owned());\n')
open(arq, "w", encoding="utf-8").write(s.replace(anc, "".join(linhas) + anc, 1))
print("  ok  tela Servidor ID/Relay: %s" % ("escondida" if perfil == "tecnico" else "configuracoes ja desativadas"))
print("  ok  HARD_SETTINGS do perfil '%s': %d trava(s)" % (perfil, len(travas)))
PYEOF2
fi

# --- SYSGA_RODAPE: "Desenvolvido por RustDesk" -> "Suporte SYSGA" ---
# E marca, nao aviso legal: copyright e licenca seguem na tela Sobre (exigencia AGPL).
# Texto literal, nao traduzido, para valer em qualquer idioma do cliente.
echo
echo "=== rodape do aplicativo ==="
python3 - <<'PYEOF_RD'
import sys, pathlib
p = pathlib.Path("flutter/lib/common.dart")
if not p.exists(): sys.exit("ABORTADO: common.dart nao existe")
s = p.read_text(encoding="utf-8")
# SYSGA 18/12/2026: versao visivel no rodape (tecnico e cliente), lida do Cargo.toml.
import re
m = re.search(r'^version = "([0-9]+\.[0-9]+\.[0-9]+)"', pathlib.Path("Cargo.toml").read_text(encoding="utf-8"), re.M)
if not m: sys.exit("ABORTADO: versao nao encontrada no Cargo.toml")
versao = m.group(1)
texto = "'Suporte SYSGA \u00b7 vers\u00e3o %s'" % versao
trocas = [
    ("launchUrl(Uri.parse('https://rustdesk.com'))", "launchUrl(Uri.parse('https://sysga.com.br'))", "link do rodape"),
    ('translate("powered_by_me")', texto, "texto do rodape"),
    ("fontSize: 9, decoration: TextDecoration.underline", "fontSize: 11, decoration: TextDecoration.underline", "tamanho do rodape"),
    ("      child: Opacity(\n          opacity: 0.5,\n          child: Text(\n            " + texto,
     "      child: Opacity(\n          opacity: 0.85,\n          child: Text(\n            " + texto, "contraste do rodape"),
]
feito = 0
for velho, novo, rotulo in trocas:
    if novo in s:
        print("  --  %s ja aplicado" % rotulo); continue
    n = s.count(velho)
    if n != 1:
        sys.exit("ABORTADO: '%s' com %d ocorrencias (esperado 1)" % (rotulo, n))
    s = s.replace(velho, novo, 1); feito += 1
if feito:
    p.write_text(s, encoding="utf-8")
    c = p.read_text(encoding="utf-8")
    if texto not in c or "sysga.com.br" not in c or "fontSize: 11, decoration" not in c or "opacity: 0.85," not in c:
        sys.exit("ABORTADO: gravou mas nao conferiu")
    if 'translate("powered_by_me")' in c:
        sys.exit("ABORTADO: o texto antigo continua la")
    print("  ok  rodape -> %s (link sysga.com.br, fonte 11, opacidade 0.85)" % texto)
PYEOF_RD

# --- SYSGA_IDENTIDADE: nome proprio do app, para CONVIVER com o RustDesk antigo ---
# Governa: pasta de config (e portanto o ID), pipe de IPC, nome do servico,
# caminho de instalacao, chave do registro, nome do exe e o UpgradeCode do MSI.
APP_NAME="${SYSGA_APP_NAME:-SysgaSuporte}"
echo
echo "=== identidade do aplicativo ==="
python3 - "$APP_NAME" <<'PYEOF_ID'
import sys, pathlib
nome = sys.argv[1]
alvos = [
    ("libs/hbb_common/src/config.rs",
     'RwLock::new("RustDesk".to_owned())',
     'RwLock::new("%s".to_owned())' % nome,
     "APP_NAME (config, pipe, servico, registro)"),
    ("flutter/windows/CMakeLists.txt",
     'set(BINARY_NAME "rustdesk")',
     'set(BINARY_NAME "%s")' % nome,
     "nome do executavel"),
    # Gerenciador de Tarefas / propriedades do exe. Empresa e copyright NAO mudam (AGPL).
    ("flutter/windows/runner/Runner.rc",
     'VALUE "FileDescription", "RustDesk Remote Desktop" "\\0"',
     'VALUE "FileDescription", "%s" "\\0"' % nome,
     "descricao do exe"),
    ("flutter/windows/runner/Runner.rc",
     'VALUE "ProductName", "RustDesk" "\\0"',
     'VALUE "ProductName", "%s" "\\0"' % nome,
     "nome do produto"),
    ("flutter/windows/runner/main.cpp",
     'std::wstring app_name = L"RustDesk";',
     'std::wstring app_name = L"%s";' % nome,
     "mutex da janela"),
]
falhou = False
for arq, velho, novo, desc in alvos:
    p = pathlib.Path(arq)
    if not p.exists():
        print("  !! ARQUIVO AUSENTE: %s" % arq); falhou = True; continue
    t = p.read_text(encoding="utf-8")
    if novo in t:
        print("  ok  %-42s (ja aplicado)" % desc); continue
    if velho not in t:
        print("  !! TRECHO NAO ENCONTRADO em %s -> %s" % (arq, velho)); falhou = True; continue
    p.write_text(t.replace(velho, novo, 1), encoding="utf-8")
    if novo not in p.read_text(encoding="utf-8"):
        print("  !! GRAVOU MAS NAO CONFERIU: %s" % arq); falhou = True; continue
    print("  ok  %-42s -> %s" % (desc, nome))
if falhou:
    sys.exit(1)
print("  ok  identidade aplicada: %s" % nome)
PYEOF_ID

# --- SYSGA_IDENTIDADE_MAC: nome e bundle proprios no Mac (SysgaTecnico.app) ---
# Sem isso o app do Mac seria "RustDesk.app" com o bundle com.carriez.rustdesk e
# SOBRESCREVERIA o RustDesk oficial em /Applications. Nao afeta o build do Windows.
echo
echo "=== identidade do aplicativo no Mac ==="
python3 - "$APP_NAME" <<'PYEOF_MAC'
import sys, pathlib
nome = sys.argv[1]
bundle = "com.sysga." + nome.lower()
falhou = False
def troca(arq, velho, novo, desc, todas=False):
    global falhou
    p = pathlib.Path(arq)
    if not p.exists():
        print("  !! ARQUIVO AUSENTE: %s" % arq); falhou = True; return
    t = p.read_text(encoding="utf-8")
    if velho not in t:
        if novo in t:
            print("  ok  %-42s (ja aplicado)" % desc); return
        print("  !! TRECHO NAO ENCONTRADO em %s -> %s" % (arq, velho)); falhou = True; return
    n = t.count(velho)
    if n != 1 and not todas:
        print("  !! TRECHO %dx (esperado 1) em %s" % (n, arq)); falhou = True; return
    t = t.replace(velho, novo) if todas else t.replace(velho, novo, 1)
    p.write_text(t, encoding="utf-8")
    if velho in p.read_text(encoding="utf-8"):
        print("  !! GRAVOU MAS NAO CONFERIU: %s" % arq); falhou = True; return
    print("  ok  %-42s -> %s (%dx)" % (desc, novo.strip(), n))
troca("flutter/macos/Runner/Configs/AppInfo.xcconfig",
      "PRODUCT_NAME = RustDesk\n", "PRODUCT_NAME = %s\n" % nome, "nome do app (.app)")
troca("flutter/macos/Runner.xcodeproj/project.pbxproj",
      "PRODUCT_BUNDLE_IDENTIFIER = com.carriez.rustdesk;",
      "PRODUCT_BUNDLE_IDENTIFIER = %s;" % bundle, "bundle id", todas=True)
troca("build.py",
      "Release/RustDesk.app/Contents/MacOS/'",
      "Release/%s.app/Contents/MacOS/'" % nome, "build.py: copia do service")
if falhou:
    sys.exit(1)
print("  ok  identidade Mac aplicada: %s.app (%s)" % (nome, bundle))
PYEOF_MAC

# --- SYSGA_AVISO_VERSAO: aviso de nova versao SYSGA (SO perfil tecnico) ---
# O app (nome != "RustDesk") nao consulta o RustDesk oficial. Aqui ele passa a
# consultar https://remoto.sysga.com.br/sysga-versao.json ({"tecnico":"X.Y.Z"}).
# O servidor informa SO o numero (validado X.Y.Z); o endereco de download e FIXO
# no codigo (github.com/sysga/rustdesk/releases/tag/sysga-X.Y.Z-tecnico).
# Sem download nem instalacao automatica: o botao so abre a pagina.
echo
echo "=== aviso de nova versao SYSGA ==="
if [ "$PERFIL" != "tecnico" ]; then
  echo "  --  perfil '$PERFIL': aviso de versao NAO incluido"
else
python3 - <<'PYEOF_AV'
import sys, re, pathlib
m = re.search(r'^version = "([0-9]+\.[0-9]+\.[0-9]+)"', pathlib.Path("Cargo.toml").read_text(encoding="utf-8"), re.M)
if not m: sys.exit("ABORTADO: versao nao encontrada no Cargo.toml")
versao = m.group(1)

c = pathlib.Path("flutter/lib/common.dart")
h = pathlib.Path("flutter/lib/desktop/pages/desktop_home_page.dart")
cs = c.read_text(encoding="utf-8"); hs = h.read_text(encoding="utf-8")
if "SYSGA_AVISO_VERSAO" in cs or "SYSGA_AVISO_VERSAO" in hs:
    print("  --  aviso de versao ja aplicado"); sys.exit(0)

def troca(s, velho, novo, rotulo):
    n = s.count(velho)
    if n != 1: sys.exit("ABORTADO: '%s' com %d ocorrencias (esperado 1)" % (rotulo, n))
    return s.replace(velho, novo, 1)

imp = "import 'package:flutter_hbb/utils/http_service.dart' as http;\n"
cs = troca(cs, imp, imp + "import 'package:http/http.dart' as sysga_http; // SYSGA_AVISO_VERSAO\n", "import http")

cs = troca(cs, "void checkUpdate() {\n  if (!isWeb) {\n",
    "void checkUpdate() {\n  sysgaVerificarVersao(); // SYSGA_AVISO_VERSAO\n  if (!isWeb) {\n", "chamada em checkUpdate")

funcao = '''
// SYSGA_AVISO_VERSAO: o servidor SYSGA informa so o numero da versao atual do
// SysgaTecnico; o endereco de download e fixo aqui. Nada e baixado sozinho.
const String kSysgaVersaoAtual = '%s';
const String kSysgaVersaoUrl = 'https://remoto.sysga.com.br/sysga-versao.json';
const String kSysgaReleaseBase =
    'https://github.com/sysga/rustdesk/releases/tag/sysga-';
bool _sysgaVerificando = false;

Future<void> sysgaVerificarVersao() async {
  if (!isWindows || _sysgaVerificando) return;
  _sysgaVerificando = true;
  try {
    final resp = await sysga_http
        .get(Uri.parse(kSysgaVersaoUrl))
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200 || resp.bodyBytes.length > 4096) return;
    final dados = jsonDecode(resp.body);
    if (dados is! Map) return;
    final v = dados['tecnico'];
    if (v is! String ||
        !RegExp(r'^[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}$').hasMatch(v)) {
      return;
    }
    if (versionCmp(v, kSysgaVersaoAtual) > 0) {
      stateGlobal.updateUrl.value = '$kSysgaReleaseBase$v-tecnico';
    }
  } catch (e) {
    debugPrint('SYSGA aviso de versao: $e');
  } finally {
    _sysgaVerificando = false;
  }
}
''' % versao
cs = cs.rstrip("\n") + "\n" + funcao

card = '''    // SYSGA_AVISO_VERSAO: card de nova versao SYSGA (link fixo do GitHub sysga/rustdesk)
    if (bind.isCustomClient() &&
        updateUrl.startsWith(kSysgaReleaseBase) &&
        updateUrl.endsWith('-tecnico') &&
        !isCardClosed) {
      final novaVersao = updateUrl
          .substring(kSysgaReleaseBase.length, updateUrl.length - '-tecnico'.length);
      return buildInstallCard(
          "Status",
          "Nova versão SYSGA disponível ($novaVersao). Você está na versão $kSysgaVersaoAtual.",
          "Baixar", () async {
        await launchUrl(Uri.parse(updateUrl));
      }, closeButton: true);
    }
'''
ancora = "    if (!bind.isCustomClient() &&\n        updateUrl.isNotEmpty &&\n"
hs = troca(hs, ancora, card + ancora, "card de atualizacao")

c.write_text(cs, encoding="utf-8"); h.write_text(hs, encoding="utf-8")
c2 = c.read_text(encoding="utf-8"); h2 = h.read_text(encoding="utf-8")
for marca, txt in [("funcao", "Future<void> sysgaVerificarVersao()"), ("versao", "kSysgaVersaoAtual = '%s'" % versao),
                   ("chamada", "sysgaVerificarVersao(); // SYSGA_AVISO_VERSAO"), ("import", "as sysga_http;")]:
    if txt not in c2: sys.exit("ABORTADO: %s nao conferiu" % marca)
if "updateUrl.startsWith(kSysgaReleaseBase)" not in h2: sys.exit("ABORTADO: card nao conferiu")
print("  ok  aviso de versao SYSGA (versao do app %s; consulta remoto.sysga.com.br/sysga-versao.json)" % versao)
PYEOF_AV
fi

# --- SYSGA_FORCA_RECOMPILA: o cache do Rust restaura target/ e o cargo pode
# considerar o hbb_common "fresco", ignorando o patch. Forcar a recompilacao.
echo
echo "=== forcando recompilacao dos crates patcheados ==="
touch libs/hbb_common/src/config.rs src/common.rs 2>/dev/null || true
if command -v cargo >/dev/null 2>&1; then
  cargo clean -p hbb_common 2>&1 | tail -2 | sed 's/^/  /' || true
  echo "  ok  cargo clean -p hbb_common"
else
  echo "  !! cargo indisponivel neste ponto (patch roda antes do toolchain?)"
fi

echo
echo "=== conferencia final ==="
grep -nE "RENDEZVOUS_SERVERS|RS_PUB_KEY|RENDEZVOUS_PORT:|RELAY_PORT:" "$CFG" | sed 's/^/  /'
grep -n "to_owned()" "$COMMON" | grep -i "sysga\|rustdesk.com" | sed 's/^/  /'
echo
echo "=== sobrou referencia ao servidor publico do RustDesk? ==="
grep -nE 'rs-(ny|sg|cn)\.rustdesk\.com|admin\.rustdesk\.com' "$CFG" "$COMMON" | sed 's/^/  /' || echo "  nenhuma"
echo
echo "PRONTO. Revise com:  git diff  (e  git -C libs/hbb_common diff)"
