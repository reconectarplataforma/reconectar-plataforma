#!/usr/bin/env bash
# Verificação das travas de acesso da plataforma Reconectar.
#
#   ./scripts/verificar-acessos.sh              # roda todos os casos
#   ./scripts/verificar-acessos.sh -v           # mostra também os que passam
#   BASE=http://outro:porta ./scripts/verificar-acessos.sh
#   MINHA_CONTA=/conta/ BASE=… ./scripts/verificar-acessos.sh
#
# Faz login de verdade como cliente, vendedor, administrador de empresas e
# administrador, e bate em cada URL restrita, comparando o código HTTP com o
# esperado. Sai com status 1 se qualquer caso falhar — serve para conferir a
# demonstração antes de apresentá-la.
#
# Por que HTTP e não `current_user_can()`: a autorização precisa valer para a
# URL digitada à mão, que é o caminho que uma auditoria vai tentar. Um teste
# que só pergunta a capacidade em PHP não prova que a requisição foi barrada;
# prova apenas que a função responde o esperado quando alguém a consulta.
#
# Complementa, não substitui, o roteiro manual em docs/ROTEIRO_PERFIS.md: o
# isolamento entre vendedores (produto de um não abre para o outro) e o
# alcance sobre empresa sem vínculo dependem de IDs do banco e são verificados
# à parte, por WP-CLI, no fim deste script.

set -uo pipefail

BASE="${BASE:-http://localhost:8090}"
SENHA_DEMO="${RECONECTAR_DEMO_SENHA:-reconectar-demo}"
SENHA_ADMIN="${RECONECTAR_ADMIN_SENHA:-reconectar-admin}"

RAIZ_PROJETO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

verboso="nao"
for argumento in "$@"; do
  case "$argumento" in
    -v|--verboso) verboso="sim" ;;
    -h|--help)
      # Linhas 2 a 22: o bloco de comentário do topo, sem o shebang.
      sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Argumento desconhecido: $argumento" >&2
      echo "Use: $(basename "${BASH_SOURCE[0]}") [-v]" >&2
      exit 2
      ;;
  esac
done

if ! command -v curl >/dev/null 2>&1; then
  echo "curl não encontrado." >&2
  exit 1
fi

# A página "Minha conta" tem o slug do idioma ativo quando o WooCommerce foi
# ativado, e ele não migra depois: `/my-account/` na máquina de
# desenvolvimento, `/minha-conta/` em produção, onde `/my-account/` responde 404.
# A fonte certa seria `woocommerce_myaccount_page_id`, mas ela mora no banco do
# servidor, que este script não alcança quando `BASE` aponta para fora — o
# WP-CLI local leria o banco da máquina errada. Daí a sondagem por HTTP, com
# `MINHA_CONTA` para um slug que não seja nenhum dos dois.
#
# Sem rota encontrada o script para, em vez de seguir: os casos do cadastro e do
# cliente acusariam 404 como falha de permissão, e o login perderia o cookie de
# teste que a primeira requisição planta.
if [ -z "${MINHA_CONTA:-}" ]; then
  for candidata in /my-account/ /minha-conta/; do
    if [ "$(curl -s -o /dev/null -w '%{http_code}' "$BASE$candidata")" = "200" ]; then
      MINHA_CONTA="$candidata"
      break
    fi
  done
fi
if [ -z "${MINHA_CONTA:-}" ]; then
  echo "Página \"Minha conta\" não encontrada em $BASE (tentei /my-account/ e /minha-conta/)." >&2
  echo "Informe o caminho: MINHA_CONTA=/caminho/ $(basename "${BASH_SOURCE[0]}")" >&2
  exit 2
fi

falhas=0
total=0

# Cada perfil ganha seu próprio jar de cookies. Reaproveitar um só entre
# perfis é a forma mais fácil de produzir um falso positivo: a sessão antiga
# continua valendo e o teste mede o acesso da pessoa errada.
autenticar() {
  local login="$1" senha="$2" jar="$3"
  rm -f "$jar"
  # A primeira requisição existe para o WordPress plantar o cookie de teste
  # que o wp-login.php exige antes de aceitar o formulário.
  curl -s -c "$jar" -o /dev/null "$BASE$MINHA_CONTA"
  curl -s -c "$jar" -b "$jar" -o /dev/null \
    --data-urlencode "log=$login" \
    --data-urlencode "pwd=$senha" \
    --data-urlencode "wp-submit=Acessar" \
    --data-urlencode "testcookie=1" \
    "$BASE/wp-login.php"
  if ! grep -q wordpress_logged_in "$jar" 2>/dev/null; then
    echo "  !! não foi possível entrar como $login" >&2
    return 1
  fi
  return 0
}

# esperado: o código HTTP, opcionalmente seguido de um trecho que precisa
# aparecer no destino do redirecionamento ("302 /dashboard/").
conferir() {
  local jar="$1" caminho="$2" esperado="$3" descricao="$4"
  local codigo_esperado="${esperado%% *}"
  local destino_esperado=""
  [ "$esperado" != "$codigo_esperado" ] && destino_esperado="${esperado#* }"

  local resposta codigo destino
  if [ -z "$jar" ]; then
    resposta="$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$BASE$caminho")"
  else
    resposta="$(curl -s -b "$jar" -o /dev/null -w '%{http_code} %{redirect_url}' "$BASE$caminho")"
  fi
  codigo="${resposta%% *}"
  destino="${resposta#* }"

  total=$((total + 1))

  local ok="sim"
  [ "$codigo" != "$codigo_esperado" ] && ok="nao"
  # Destino com `=` na frente compara inteiro: "302 =$BASE/" é a home e só
  # ela, enquanto a comparação por trecho aceitaria qualquer URL do site.
  if [[ "$destino_esperado" == =* ]]; then
    [ "$destino" != "${destino_esperado#=}" ] && ok="nao"
  elif [ -n "$destino_esperado" ] && [[ "$destino" != *"$destino_esperado"* ]]; then
    ok="nao"
  fi

  if [ "$ok" = "sim" ]; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "$caminho" "$descricao"
    return 0
  fi

  printf '  FALHA %-24s esperado %s, veio %s %s\n' "$caminho" "$esperado" "$codigo" "$destino"
  falhas=$((falhas + 1))
  return 1
}

# Confere a presença ou a ausência de um trecho no corpo da resposta.
#
# Os casos de cadastro de loja não cabem em `conferir`: o servidor devolve 200 e
# o formulário certo — o que se verifica é que um campo específico não está mais
# lá. Um 200 sozinho não distingue "o cadastro de cliente funciona" de "o
# formulário de vendedor continua no ar".
#
# esperado: "presente" ou "ausente".
conferir_corpo() {
  local jar="$1" caminho="$2" agulha="$3" esperado="$4" descricao="$5"
  local corpo encontrado="ausente"

  if [ -z "$jar" ]; then
    corpo="$(curl -s "$BASE$caminho")"
  else
    corpo="$(curl -s -b "$jar" "$BASE$caminho")"
  fi

  case "$corpo" in
    *"$agulha"*) encontrado="presente" ;;
  esac

  total=$((total + 1))

  if [ "$encontrado" = "$esperado" ]; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "$caminho" "$descricao"
    return 0
  fi

  printf '  FALHA %-24s %s: "%s" %s\n' "$caminho" "$descricao" "$agulha" "$encontrado"
  falhas=$((falhas + 1))
  return 1
}

# Consulta pontual ao banco. Existe porque parte dos casos depende de um ID que
# só o banco conhece — o da empresa que o administrador NÃO administra, que é
# justamente o caso mais importante e o único que não cabe numa URL fixa.
#
# `tail -1` porque o `docker compose run` imprime as linhas de criação do
# container antes da saída do comando; `tr -d '\r'` porque elas vêm com CR.
#
# O banco consultado é sempre o do `docker compose` desta máquina. Com `BASE`
# apontando para outro servidor, ele não é o banco que atende as requisições: os
# IDs viriam da instalação errada, e a conferência do POST forjado leria
# "inexistente" num banco onde ninguém tentou cadastrar nada — um caso de
# segurança passando sem ter medido. Fora de `localhost` esses casos são
# pulados, e só a parte HTTP roda.
banco_alcancavel() {
  case "$BASE" in
    http://localhost|http://localhost:*|http://127.0.0.1|http://127.0.0.1:*) ;;
    *) return 1 ;;
  esac
  docker compose version >/dev/null 2>&1
}

wp_eval() {
  if ! banco_alcancavel; then
    return 1
  fi
  ( cd "$RAIZ_PROJETO" && docker compose run --rm wpcli wp eval "$1" 2>/dev/null ) | tail -1 | tr -d '\r'
}

echo "Verificando $BASE"
echo

echo "Visitante deslogado"
conferir "" "/comunidade/"      "302 wp-login.php" "vai ao login, com retorno"
conferir "" "/painel-empresas/" "302 wp-login.php" "o painel de empresas não é público"
conferir "" "/"                 "200"              "a vitrine é pública"

echo "Cadastro de loja (só administrador e administrador de empresas)"
# A opção `show_register_as_vendor` do Dokan fecha apenas o checkbox do
# formulário do WooCommerce. Os casos abaixo cobrem as outras portas, que só
# `Reconectar_Cadastro_De_Lojas` fecha — e a última delas, o POST forjado, é a
# única que prova a trava do servidor: as demais provam que a tela não oferece.
conferir      ""                  "/vendor-onboarding/" "404"      "a página de onboarding do Dokan saiu do ar"
conferir_corpo "" "$MINHA_CONTA" 'name="shopname"'  "ausente"  "registro sem campos de loja"
conferir_corpo "" "$MINHA_CONTA" 'name="role"'      "presente" "registro declara o papel que o servidor aceita"

JAR_FORJADO=/tmp/reconectar-acessos-forjado.txt
EMAIL_FORJADO="verificacao-forjada@example.invalid"
rm -f "$JAR_FORJADO"
nonce_registro="$(curl -s -c "$JAR_FORJADO" "$BASE$MINHA_CONTA" \
  | grep -o 'name="woocommerce-register-nonce" value="[^"]*"' | head -1 | sed 's/.*value="//;s/"$//')"

# Sem o banco, o POST não é enviado: se a trava falhasse, o vendedor forjado
# ficaria no servidor, porque a limpeza é a mesma consulta que confere.
if ! banco_alcancavel; then
  echo "  --    banco fora de alcance (sem Docker Compose, ou BASE fora de localhost); POST forjado não verificado"
elif [ -z "$nonce_registro" ]; then
  echo "  --    formulário de registro indisponível; POST forjado não verificado"
else
  curl -s -b "$JAR_FORJADO" -c "$JAR_FORJADO" -o /dev/null -X POST "$BASE$MINHA_CONTA" \
    --data-urlencode "email=$EMAIL_FORJADO" \
    --data-urlencode "password=verificacao-$RANDOM-$RANDOM" \
    --data-urlencode "role=seller" \
    --data-urlencode "fname=Verificacao" \
    --data-urlencode "lname=Forjada" \
    --data-urlencode "phone=82900000000" \
    --data-urlencode "shopname=Loja Forjada" \
    --data-urlencode "shopurl=loja-forjada-verificacao" \
    --data-urlencode "woocommerce-register-nonce=$nonce_registro" \
    --data-urlencode "register=Register"

  # A limpeza vai junto da consulta, e não num passo seguinte: se a trava
  # falhar, o vendedor forjado não pode sobreviver à verificação que o criou.
  resultado_forjado="$(wp_eval '
    $u = get_user_by( "email", "'"$EMAIL_FORJADO"'" );
    if ( ! $u ) { echo "inexistente"; }
    else {
      $papeis = implode( ",", $u->roles );
      require_once ABSPATH . "wp-admin/includes/user.php";
      wp_delete_user( $u->ID );
      echo $papeis;
    }')"

  total=$((total + 1))
  if [ -z "$resultado_forjado" ]; then
    total=$((total - 1))
    echo "  --    banco fora de alcance (sem Docker Compose, ou BASE fora de localhost); POST forjado não verificado"
  elif [ "$resultado_forjado" = "inexistente" ]; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "$MINHA_CONTA" "POST com role=seller recusado"
  else
    printf '  FALHA %-24s POST com role=seller criou usuário (%s)\n' "$MINHA_CONTA" "$resultado_forjado"
    falhas=$((falhas + 1))
  fi
fi
rm -f "$JAR_FORJADO"

echo "Compra e avaliação só com login"
# As duas travas são opções do núcleo (`woocommerce_enable_guest_checkout` e
# `comment_registration`), gravadas pelo `provision.sh`; antes dele, medido nos
# dois ambientes, o visitante finalizava pedido e deixava avaliação com nota.
#
# O produto e o checkout são descobertos pela página, não fixados: os slugs saem
# no idioma da ativação do WooCommerce — `/product/` e `/checkout/` aqui,
# `/produto/` e `/finalizar-compra/` em produção. O primeiro produto simples da
# home serve, porque precisa do `add-to-cart` para montar o carrinho.
JAR_VISITANTE=/tmp/reconectar-acessos-visitante.txt
rm -f "$JAR_VISITANTE"
PRODUTO=""
ID_PRODUTO=""
for url_produto in $(curl -s "$BASE/" | grep -o 'href="[^"]*/\(product\|produto\)/[^"#?]*"' | sed 's/^href="//;s/"$//' | sort -u | head -10); do
  ID_PRODUTO="$(curl -s "$url_produto" | grep -o 'name="add-to-cart" value="[0-9]*"' | head -1 | grep -o '[0-9]*' || true)"
  if [ -n "$ID_PRODUTO" ]; then
    PRODUTO="/${url_produto#*://*/}"
    break
  fi
done

if [ -z "$PRODUTO" ]; then
  echo "  --    nenhum produto simples na home; compra e avaliação não verificadas"
else
  conferir_corpo "" "$PRODUTO" 'id="commentform"' "ausente"  "visitante não recebe o formulário de avaliação"
  conferir_corpo "" "$PRODUTO" 'class="must-log-in"' "presente" "visitante recebe o convite para entrar"

  curl -s -c "$JAR_VISITANTE" -b "$JAR_VISITANTE" -o /dev/null -X POST "$BASE/?wc-ajax=add_to_cart" \
    -d "product_id=$ID_PRODUTO&quantity=1"
  FINALIZAR_COMPRA=""
  for candidata in /checkout/ /finalizar-compra/; do
    if [ "$(curl -s -b "$JAR_VISITANTE" -o /dev/null -w '%{http_code}' "$BASE$candidata")" = "200" ]; then
      FINALIZAR_COMPRA="$candidata"
      break
    fi
  done

  if [ -z "$FINALIZAR_COMPRA" ]; then
    echo "  --    checkout não encontrado (tentei /checkout/ e /finalizar-compra/); compra não verificada"
  else
    # Com o carrinho cheio: sem ele o checkout redireciona ao carrinho, e a
    # ausência dos campos não provaria nada.
    conferir_corpo "$JAR_VISITANTE" "$FINALIZAR_COMPRA" 'id="billing_email"'    "ausente"  "visitante não recebe o formulário de compra"
    conferir_corpo "$JAR_VISITANTE" "$FINALIZAR_COMPRA" 'rc-entrada-checkout'   "presente" "visitante recebe o login no checkout"
    conferir_corpo "$JAR_VISITANTE" "$FINALIZAR_COMPRA" 'name="redirect" value="'"$BASE$FINALIZAR_COMPRA"'"' "presente" "o login volta ao checkout"
  fi

  # A tela sem formulário prova só que ele não é oferecido; quem prova a trava é
  # o POST direto. Sem o banco ele não é enviado, pelo mesmo motivo do POST
  # forjado: se a trava falhasse, a avaliação ficaria no servidor.
  ID_AVALIADO="$(wp_eval 'echo url_to_postid( home_url( "'"$PRODUTO"'" ) );')"
  if ! banco_alcancavel || [ -z "$ID_AVALIADO" ] || [ "$ID_AVALIADO" = "0" ]; then
    echo "  --    banco fora de alcance (sem Docker Compose, ou BASE fora de localhost); POST de avaliação não verificado"
  else
    EMAIL_AVALIACAO="verificacao-avaliacao@example.invalid"
    codigo_avaliacao="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/wp-comments-post.php" \
      --data-urlencode "comment_post_ID=$ID_AVALIADO" \
      --data-urlencode "rating=5" \
      --data-urlencode "comment=Verificação de avaliação anônima" \
      --data-urlencode "author=Verificação" \
      --data-urlencode "email=$EMAIL_AVALIACAO")"
    # A limpeza vai junto da consulta, como no POST forjado. O `type` é
    # obrigatório: o WooCommerce tira `review` da consulta padrão de
    # comentários, e sem ele a contagem dava 0 com a avaliação gravada — a
    # verificação acusava só pelo HTTP, e a limpeza não apagava nada.
    avaliacoes_criadas="$(wp_eval '
      $c = get_comments( array( "author_email" => "'"$EMAIL_AVALIACAO"'", "status" => "all", "type" => "review", "fields" => "ids" ) );
      foreach ( $c as $id ) { wp_delete_comment( $id, true ); }
      echo count( $c );')"

    total=$((total + 1))
    if [ "$codigo_avaliacao" = "403" ] && [ "$avaliacoes_criadas" = "0" ]; then
      [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "/wp-comments-post.php" "avaliação anônima recusada"
    else
      printf '  FALHA %-24s avaliação anônima: HTTP %s, %s gravada(s)\n' "/wp-comments-post.php" "$codigo_avaliacao" "$avaliacoes_criadas"
      falhas=$((falhas + 1))
    fi
  fi
fi
rm -f "$JAR_VISITANTE"

echo "Cliente (demo-cliente-marina)"
JAR_CLIENTE=/tmp/reconectar-acessos-cliente.txt
if autenticar "demo-cliente-marina" "$SENHA_DEMO" "$JAR_CLIENTE"; then
  conferir "$JAR_CLIENTE" "$MINHA_CONTA"   "200"                "a própria conta"
  conferir "$JAR_CLIENTE" "/wp-admin/"     "302 $MINHA_CONTA"   "sem painel administrativo"
  conferir "$JAR_CLIENTE" "/dashboard/avaliacoes-pendentes/" "302 /"   "não vê as pendências de loja alguma"
  # O lado da permissão da trava de avaliação: uma que negasse a todos passaria
  # nos casos do visitante.
  if [ -n "$PRODUTO" ]; then
    conferir_corpo "$JAR_CLIENTE" "$PRODUTO" 'id="commentform"' "presente" "cliente recebe o formulário de avaliação"
  fi
  conferir "$JAR_CLIENTE" "/dashboard/"    "302"                "sem painel de vendedor"
  conferir "$JAR_CLIENTE" "/comunidade/"   "403"                "sem comunidade"
  conferir "$JAR_CLIENTE" "/activity/"     "403"                "sem diretório da comunidade"
  conferir "$JAR_CLIENTE" "/forums/"       "403"                "sem fóruns"
  conferir "$JAR_CLIENTE" "/painel-empresas/" "403"             "não administra empresa alguma"
else
  falhas=$((falhas + 1))
fi

echo "Vendedor (demo-sabor-da-terra)"
JAR_VENDEDOR=/tmp/reconectar-acessos-vendedor.txt
if autenticar "demo-sabor-da-terra" "$SENHA_DEMO" "$JAR_VENDEDOR"; then
  conferir "$JAR_VENDEDOR" "/dashboard/"            "200"              "o painel é dele"
  # A aba nova precisa do flush de reescrita (`Reconectar_Migracoes`, versão 7):
  # sem ele o item aparece no menu e a tela responde 404.
  conferir "$JAR_VENDEDOR" "/dashboard/avaliacoes-pendentes/" "200"      "vê as avaliações pendentes"
  conferir_corpo "$JAR_VENDEDOR" "/dashboard/avaliacoes-pendentes/" 'rc-avaliacoes-pendentes' "presente" "a aba desenha a lista, não a home do painel"
  conferir "$JAR_VENDEDOR" "/comunidade/"           "302 /activity/" "participa da comunidade, pelo diretório"
  conferir "$JAR_VENDEDOR" "/activity/"             "200" "participa da comunidade"
  conferir "$JAR_VENDEDOR" "/forums/"               "200"              "a listagem de perguntas"
  conferir "$JAR_VENDEDOR" "/wp-admin/"             "302 /dashboard/"  "volta ao painel dele"
  conferir "$JAR_VENDEDOR" "/wp-admin/plugins.php"  "403"              "não gere plugins"
  # `restaurar_gestao_de_foruns()` devolve `edit_forums` a quem o papel já
  # autorizou. O vendedor participa do fórum e não o administra: se um dia a
  # capacidade vazar para o papel `seller`, é esta linha que avisa. O 302 é o
  # portão do `/wp-admin` chegando primeiro — negação mais forte que o 403, e
  # esperar 403 aqui exigiria que a trava fosse *mais fraca* para passar.
  conferir "$JAR_VENDEDOR" "/wp-admin/edit.php?post_type=forum" "302 /dashboard/" "participa do fórum, não o administra"
  conferir "$JAR_VENDEDOR" "/painel-empresas/"      "403"              "vender não é administrar a empresa"
  # A listagem de lojas é rota nova, e rota nova é porta nova: sem este caso, o
  # dia em que `/painel-empresas/loja/` deixasse de passar por `proteger()`
  # abriria a relação de todas as lojas a quem só administra a própria.
  conferir "$JAR_VENDEDOR" "/painel-empresas/loja/" "403"              "a listagem de lojas é do painel gerencial"
  # Os itens Empresas e Lojas da barra lateral levam `permission` com o portão do
  # painel gerencial, e o Dokan filtra por ela. Se a chave cair, a loja passa a
  # ver dois itens que respondem 403 — sem vazar dado, e por isso sem nenhum
  # outro caso que acuse.
  conferir_corpo "$JAR_VENDEDOR" "/dashboard/" '"rc-empresas"' "ausente" "a barra da loja não traz o painel gerencial"
else
  falhas=$((falhas + 1))
fi

# Os dois IDs vêm do banco: o painel identifica a empresa por ID na URL, e o
# caso que interessa — abrir a empresa sem vínculo — não tem como ser escrito sem
# saber qual é. Quando a carga de demonstração não está instalada, ficam vazios
# e os dois casos correspondentes são pulados com aviso, em vez de falharem por
# ausência de dado.
ID_NOSSO_CHAO="$(wp_eval '$p = get_page_by_path( "nosso-chao", OBJECT, "reconectar_empresa" ); echo $p ? $p->ID : "";')"
ID_BEM_VIVER="$(wp_eval '$p = get_page_by_path( "bem-viver", OBJECT, "reconectar_empresa" ); echo $p ? $p->ID : "";')"

# Os dois alvos da tela de edição de usuário, pela mesma razão: `user-edit.php`
# identifica a conta por ID, e o caso que interessa — o Administrador tentando
# abrir a conta do Super Administrador — não existe sem saber qual é.
ID_SUPER="$(wp_eval '$u = get_user_by( "login", "admin" ); echo $u ? $u->ID : "";')"
ID_LOJA_SABOR="$(wp_eval '$u = get_user_by( "login", "demo-sabor-da-terra" ); echo $u ? $u->ID : "";')"

# Desde a versão 10 das capacidades, o `/wp-admin` é só do Super Administrador.
# O Administrador e o Moderador operam pelo `/painel-empresas/` e pelas telas de
# `/gestao/<area>/`, e o portão os devolve à tela de módulos.
#
# Os dois códigos de negação abaixo não são incoerência, e cada um prova uma
# coisa. As telas que `menu.php` reprova por capacidade — posts, menus, rodapé,
# comentários — morrem num `wp_die( …, 403 )` **antes** de o portão rodar: o 403
# prova que a capacidade saiu do papel. As que o papel ainda alcançaria —
# usuários, mídia, fórum, campanhas — passam por ali e saem em 302 para
# `/modulos/`: é o que prova que o portão está de pé. Esperar um código só nas
# duas listas daria falha onde não há, ou um verde que não mede o portão.
echo "Administrador (demo-admin-nosso-chao)"
JAR_EMPRESAS=/tmp/reconectar-acessos-empresas.txt
if autenticar "demo-admin-nosso-chao" "$SENHA_DEMO" "$JAR_EMPRESAS"; then
  conferir "$JAR_EMPRESAS" "/painel-empresas/"      "200" "o painel é dele"
  conferir "$JAR_EMPRESAS" "/painel-empresas/loja/" "200" "a listagem de todas as lojas"
  # A moldura do Dokan, sem `dokandar`. Os três casos de corpo cobrem o que um
  # 200 não distingue: a tela pode responder certo e ter caído na casca da
  # vitrine (sem o contêiner do React), ou ter caído na moldura carregando a
  # barra de um vendedor. `"products"` é a chave do item de produtos no
  # `sidebarNav`; a ausência dela é a prova de que nenhum item de venda vazou.
  conferir_corpo "$JAR_EMPRESAS" "/painel-empresas/" 'id="dokan-vendor-dashboard-layout-root"' "presente" "abre na moldura do painel do Dokan"
  conferir_corpo "$JAR_EMPRESAS" "/painel-empresas/" '"rc-lojas"'  "presente" "a barra lateral traz Empresas e Lojas"
  conferir_corpo "$JAR_EMPRESAS" "/painel-empresas/" '"products"'  "ausente"  "a barra lateral não traz item de venda"
  conferir_corpo "$JAR_EMPRESAS" "/painel-empresas/" 'rc-painel-empresas__menu' "ausente" "o menu próprio sai, a barra do Dokan o substitui"
  conferir "$JAR_EMPRESAS" "/comunidade/"           "302 /activity/" "participa da comunidade, pelo diretório"
  conferir "$JAR_EMPRESAS" "/activity/"             "200" "participa da comunidade"
  conferir "$JAR_EMPRESAS" "/wp-admin/"             "302 /modulos/" "o painel técnico é só do Super Administrador"
  conferir "$JAR_EMPRESAS" "/wp-admin/users.php"    "302 /modulos/" "a conta da loja se gere na ficha dela"
  conferir "$JAR_EMPRESAS" "/wp-admin/upload.php"   "302 /modulos/" "a mídia chega pelas telas de gestão"
  conferir "$JAR_EMPRESAS" "/wp-admin/edit.php"     "403" "não há post a escrever"
  conferir "$JAR_EMPRESAS" "/wp-admin/post-new.php?post_type=page" "403" "página é do Super Administrador"
  conferir "$JAR_EMPRESAS" "/wp-admin/nav-menus.php" "403" "menu é do Super Administrador"
  conferir "$JAR_EMPRESAS" "/wp-admin/widgets.php"  "403" "rodapé é do Super Administrador"
  conferir "$JAR_EMPRESAS" "/wp-admin/edit-comments.php" "403" "modera em /gestao/moderacao/"
  conferir "$JAR_EMPRESAS" "/wp-admin/plugins.php"  "403" "não gere plugins"
  conferir "$JAR_EMPRESAS" "/wp-admin/theme-editor.php" "403" "não edita arquivo de tema"
  conferir "$JAR_EMPRESAS" "/wp-admin/options-general.php" "403" "não configura a instalação"
  conferir "$JAR_EMPRESAS" "/wp-admin/edit.php?post_type=product" "403" "produto é da loja, não dele"
  conferir "$JAR_EMPRESAS" "/dashboard/"            "302" "não é vendedor"

  # O fórum se administra em `/gestao/foruns/` e se modera no próprio tópico; a
  # capacidade continua no papel, e é o portão que fecha a porta do `/wp-admin`.
  # As duas últimas linhas são o outro lado: o keymaster teria junto as
  # Configurações e a ferramenta de **redefinição**, que apaga o fórum inteiro.
  conferir "$JAR_EMPRESAS" "/wp-admin/edit.php?post_type=forum"     "302 /modulos/" "administra os fóruns pela gestão"
  conferir "$JAR_EMPRESAS" "/wp-admin/post-new.php?post_type=forum" "302 /modulos/" "cria fóruns pela gestão"
  conferir "$JAR_EMPRESAS" "/wp-admin/edit.php?post_type=topic"     "302 /modulos/" "modera os tópicos no fórum"
  conferir "$JAR_EMPRESAS" "/wp-admin/options-general.php?page=bbpress" "403" "não configura o bbPress"
  conferir "$JAR_EMPRESAS" "/wp-admin/tools.php?page=bbp-repair"    "403" "não redefine o fórum"

  if [ -n "$ID_NOSSO_CHAO" ] && [ -n "$ID_BEM_VIVER" ]; then
    conferir "$JAR_EMPRESAS" "/painel-empresas/empresa/$ID_NOSSO_CHAO/" "200" "abre a empresa que administra"
    # Era 403 até a versão 8 das capacidades: todo Administrador alcança todas
    # as empresas desde então (`CAP_TODAS_AS_EMPRESAS` no papel). O vínculo
    # segue gravado, e é por ele que o caso continua distinguindo as duas.
    conferir "$JAR_EMPRESAS" "/painel-empresas/empresa/$ID_BEM_VIVER/"  "200" "abre também a empresa a que não está vinculado"
  else
    echo "  --    carga de demonstração ausente; alcance sobre empresa sem vínculo não verificado por URL"
  fi

  # A escalada de privilégio pela tela. Com `edit_users` fora do papel e o
  # portão na frente, nenhuma ficha de usuário abre — nem a do Super
  # Administrador, nem a de uma loja, cuja senha se manda pela ficha da loja.
  if [ -n "$ID_SUPER" ] && [ -n "$ID_LOJA_SABOR" ]; then
    conferir "$JAR_EMPRESAS" "/wp-admin/user-edit.php?user_id=$ID_SUPER"      "302 /modulos/" "não edita o Super Administrador"
    conferir "$JAR_EMPRESAS" "/wp-admin/user-edit.php?user_id=$ID_LOJA_SABOR" "302 /modulos/" "não edita a conta da loja no /wp-admin"
    conferir_corpo "$JAR_EMPRESAS" "/painel-empresas/loja/$ID_LOJA_SABOR/" 'value="loja_enviar_senha"' "presente" "a ficha da loja oferece o link de senha"
  else
    echo "  --    contas ausentes; escalada por URL não verificada"
  fi
else
  falhas=$((falhas + 1))
fi

# O Moderador de Conteúdo não tem escopo de empresa — ele modera a plataforma
# inteira —, e é por isso que `/painel-empresas/` lhe é negado: moderar conteúdo
# não é administrar cadastro de loja. Os dois lados precisam estar aqui, porque
# uma regressão que lhe desse o painel gerencial não mudaria nenhuma outra tela.
echo "Moderador de Conteúdo (demo-moderador)"
JAR_MODERADOR=/tmp/reconectar-acessos-moderador.txt
if autenticar "demo-moderador" "$SENHA_DEMO" "$JAR_MODERADOR"; then
  conferir "$JAR_MODERADOR" "/wp-admin/"              "302 /modulos/" "o painel técnico é só do Super Administrador"
  conferir "$JAR_MODERADOR" "/wp-admin/nav-menus.php" "403" "menu é do Super Administrador"
  conferir "$JAR_MODERADOR" "/wp-admin/widgets.php"   "403" "rodapé é do Super Administrador"
  conferir "$JAR_MODERADOR" "/wp-admin/edit.php"      "403" "não há post a escrever"
  conferir "$JAR_MODERADOR" "/wp-admin/post-new.php?post_type=page" "403" "página é do Super Administrador"
  conferir "$JAR_MODERADOR" "/wp-admin/edit-comments.php" "403" "modera em /gestao/moderacao/"
  conferir "$JAR_MODERADOR" "/wp-admin/edit.php?post_type=reconectar_campanha" "302 /modulos/" "publica campanhas pela gestão"
  conferir "$JAR_MODERADOR" "/comunidade/"           "302 /activity/" "modera a comunidade, pelo diretório"
  conferir "$JAR_MODERADOR" "/activity/"             "200" "modera a comunidade"
  conferir "$JAR_MODERADOR" "/forums/"                "200" "tem acesso ao fórum"
  conferir "$JAR_MODERADOR" "/wp-admin/edit.php?post_type=forum"     "302 /modulos/" "administra os fóruns pela gestão"
  conferir "$JAR_MODERADOR" "/wp-admin/edit.php?post_type=topic"     "302 /modulos/" "modera os tópicos no fórum"
  conferir "$JAR_MODERADOR" "/wp-admin/options-general.php?page=bbpress" "403" "não configura o bbPress"
  conferir "$JAR_MODERADOR" "/wp-admin/tools.php?page=bbp-repair"    "403" "não redefine o fórum"
  conferir "$JAR_MODERADOR" "/wp-admin/users.php"     "302 /modulos/" "não configura usuários"
  conferir "$JAR_MODERADOR" "/wp-admin/plugins.php"   "403" "não gere plugins"
  conferir "$JAR_MODERADOR" "/wp-admin/theme-editor.php" "403" "não edita arquivo de tema"
  conferir "$JAR_MODERADOR" "/wp-admin/edit.php?post_type=product" "403" "produto é da loja"
  conferir "$JAR_MODERADOR" "/painel-empresas/"       "403" "moderar não é administrar empresa"
  conferir "$JAR_MODERADOR" "/dashboard/"             "302 /modulos/" "não é vendedor; vai à escolha de módulo"

  # A moldura de moderação: as três áreas abrem com a barra lateral do Dokan, e
  # o topo diz o nome do módulo. O nome sai em JSON, com os acentos escapados.
  conferir_corpo "$JAR_MODERADOR" "/forums/" "rc-no-painel-da-loja" "presente" "fórum na moldura de moderação"
  conferir_corpo "$JAR_MODERADOR" "/forums/" '"name":"Modera\u00e7\u00e3o"' "presente" "topo diz Moderação"
  conferir_corpo "$JAR_MODERADOR" "/forums/" '"rc-painel-wp"' "ausente" "a barra não leva mais ao /wp-admin"
  conferir_corpo "$JAR_MODERADOR" "/forums/" "rc-cabecalho" "ausente" "sem o cabeçalho do mercado"
  conferir_corpo "$JAR_MODERADOR" "/forums/" '"products"' "ausente" "a barra lateral não traz item de venda"
  # O rótulo sai do bundle React; o que o HTML traz é a tradução que o alimenta.
  conferir_corpo "$JAR_MODERADOR" "/forums/" '"Visit Store":["Ir ao mercado"]' "presente" "o topo diz Ir ao mercado"

  if [ -n "$ID_LOJA_SABOR" ]; then
    conferir "$JAR_MODERADOR" "/wp-admin/user-edit.php?user_id=$ID_LOJA_SABOR" "302 /modulos/" "não edita conta de loja"
  fi
else
  falhas=$((falhas + 1))
fi

echo "Super Administrador (admin)"
JAR_ADMIN=/tmp/reconectar-acessos-admin.txt
if autenticar "admin" "$SENHA_ADMIN" "$JAR_ADMIN"; then
  conferir "$JAR_ADMIN" "/wp-admin/"            "200" "painel completo"
  conferir "$JAR_ADMIN" "/wp-admin/plugins.php" "200" "gere plugins"
  conferir "$JAR_ADMIN" "/comunidade/"           "302 /activity/" "administra a comunidade, pelo diretório"
  conferir "$JAR_ADMIN" "/activity/"             "200" "administra a comunidade"
  conferir "$JAR_ADMIN" "/painel-empresas/"     "200" "também administra empresas"
  conferir_corpo "$JAR_ADMIN" "/dashboard/" '"rc-empresas"' "presente" "o painel do Dokan dele leva ao painel gerencial"
else
  falhas=$((falhas + 1))
fi

# A tela de módulos: Loja, Administrador, Moderador e Super Administrador
# escolhem por onde começar, a cada login. O login se mede pelo `Location` da resposta do formulário, e não
# pelo jar já autenticado acima: a tela só existe se o destino for trocado ali.
#
# Os dois lados de cada trava. O cliente não pode cair na tela — perderia a
# conta —, e um destino explícito precisa vencer, ou quem entrou por um link do
# fórum perderia o caminho. O Super Administrador cai nela desde que ganhou o
# cartão "Painel Admin", que é o caminho dele ao `/wp-admin`.
echo "Tela de módulos"

# Entra com o formulário do `wp-login.php` num jar descartável e devolve
# "<código> <destino>". `redirect_to` é opcional.
destino_do_login() {
  local login="$1" senha="$2" pedido="${3:-}" jar
  jar="$(mktemp)"
  curl -s -c "$jar" -o /dev/null "$BASE/wp-login.php"
  if [ -n "$pedido" ]; then
    curl -s -c "$jar" -b "$jar" -o /dev/null -w '%{http_code} %{redirect_url}' \
      --data-urlencode "log=$login" --data-urlencode "pwd=$senha" \
      --data-urlencode "wp-submit=Acessar" --data-urlencode "testcookie=1" \
      --data-urlencode "redirect_to=$pedido" "$BASE/wp-login.php"
  else
    curl -s -c "$jar" -b "$jar" -o /dev/null -w '%{http_code} %{redirect_url}' \
      --data-urlencode "log=$login" --data-urlencode "pwd=$senha" \
      --data-urlencode "wp-submit=Acessar" --data-urlencode "testcookie=1" "$BASE/wp-login.php"
  fi
  rm -f "$jar"
}

# esperado: o código e um trecho do destino, como em `conferir`.
conferir_login() {
  local login="$1" senha="$2" pedido="$3" esperado="$4" descricao="$5"
  local resposta
  resposta="$(destino_do_login "$login" "$senha" "$pedido")"
  total=$((total + 1))
  if [ "${resposta%% *}" = "${esperado%% *}" ] && [[ "${resposta#* }" == *"${esperado#* }"* ]]; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "login $login" "$descricao"
    return 0
  fi
  printf '  FALHA %-24s esperado %s, veio %s\n' "login $login" "$esperado" "$resposta"
  falhas=$((falhas + 1))
  return 1
}

conferir_login "demo-sabor-da-terra"   "$SENHA_DEMO"  "" "302 /modulos/" "a loja escolhe o módulo ao entrar"
conferir_login "demo-admin-nosso-chao" "$SENHA_DEMO"  "" "302 /modulos/" "o Administrador escolhe o módulo ao entrar"
conferir_login "demo-moderador"        "$SENHA_DEMO"  "" "302 /modulos/" "o Moderador escolhe o módulo ao entrar"
conferir_login "admin"                 "$SENHA_ADMIN" "" "302 /modulos/" "o Super Administrador escolhe o módulo ao entrar"
conferir_login "admin"                 "$SENHA_ADMIN" "$BASE/wp-admin/plugins.php" "302 /wp-admin/plugins.php" "destino explícito vence a escolha do Super Administrador"
conferir_login "demo-moderador"        "$SENHA_DEMO"  "$BASE/forums/" "302 /forums/" "destino explícito vence a escolha"
conferir_login "demo-sabor-da-terra"   "$SENHA_DEMO"  "$BASE/forums/" "302 /forums/" "destino explícito vence o painel da loja"
total=$((total + 1))
for login_fora in "demo-cliente-marina:$SENHA_DEMO"; do
  resposta="$(destino_do_login "${login_fora%%:*}" "${login_fora#*:}")"
  if [[ "$resposta" == *"/modulos/"* ]]; then
    printf '  FALHA %-24s não escolhe módulo, e foi levado à tela: %s\n' "login ${login_fora%%:*}" "$resposta"
    falhas=$((falhas + 1))
  else
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "login ${login_fora%%:*}" "não passa pela tela de módulos"
  fi
done

conferir "" "/modulos/" "302 wp-login.php" "visitante vai ao login, com retorno"
[ -f "$JAR_CLIENTE" ]  && conferir "$JAR_CLIENTE" "/modulos/" "302" "o cliente não escolhe módulo"
if [ -f "$JAR_ADMIN" ]; then
  conferir "$JAR_ADMIN" "/modulos/" "200" "o Super Administrador escolhe módulo"
  conferir_corpo "$JAR_ADMIN" "/modulos/" '/wp-admin/" aria-describedby="rc-modulo-painel-admin"' "presente" "o Painel Admin leva ao /wp-admin"
  conferir_corpo "$JAR_ADMIN" "/modulos/" 'rc-modulos__cartao--painel"' "ausente" "o Super Administrador não recebe o painel da loja"
fi
if [ -f "$JAR_VENDEDOR" ]; then
  conferir_corpo "$JAR_VENDEDOR" "/modulos/" ">Ver minha loja<" "presente" "o Mercado da loja é a vitrine dela"
  conferir_corpo "$JAR_VENDEDOR" "/modulos/" '/store/demo-sabor-da-terra/" aria-describedby="rc-modulo-mercado"' "presente" "a vitrine é a da própria loja"
  conferir_corpo "$JAR_VENDEDOR" "/modulos/" '/dashboard/" aria-describedby="rc-modulo-mercado"' "ausente" "o Mercado da loja não leva ao painel dela"
  conferir_corpo "$JAR_VENDEDOR" "/modulos/" "rc-modulos__cartao--praca" "presente" "a Praça está na tela"
  conferir_corpo "$JAR_VENDEDOR" "/modulos/" '/dashboard/" aria-describedby="rc-modulo-painel"' "presente" "o Painel da loja leva ao /dashboard/"
  conferir_corpo "$JAR_VENDEDOR" "/modulos/" "rc-modulo-painel-admin" "ausente" "a loja não recebe o Painel Admin"
  conferir_corpo "$JAR_VENDEDOR" "/modulos/" 'class="rc-enquete"' "ausente" "a enquete não cobre os cartões"
  conferir_corpo "$JAR_VENDEDOR" "/dashboard/" '"rc-modulos"' "presente" "volta à escolha pela barra do painel"
  conferir_corpo "$JAR_VENDEDOR" "$MINHA_CONTA" "navigation-link--rc-modulos" "presente" "volta à escolha pelo menu da conta"
fi
[ -f "$JAR_EMPRESAS" ]  && conferir_corpo "$JAR_EMPRESAS"  "/modulos/" ">Abrir painel de empresas<" "presente" "o Mercado do Administrador é o painel de empresas"
[ -f "$JAR_MODERADOR" ] && conferir_corpo "$JAR_MODERADOR" "/modulos/" ">Ir ao mercado<" "presente" "o Mercado do Moderador é a vitrine"
[ -f "$JAR_MODERADOR" ] && conferir_corpo "$JAR_MODERADOR" "/modulos/" "rc-modulos__lista--3" "presente" "o Moderador não recebe cartão de painel"
[ -f "$JAR_EMPRESAS" ]  && conferir_corpo "$JAR_EMPRESAS"  "/modulos/" "rc-modulos__lista--3" "presente" "o Administrador não recebe cartão de painel"
[ -f "$JAR_CLIENTE" ]   && conferir_corpo "$JAR_CLIENTE"   "$MINHA_CONTA" "navigation-link--rc-modulos" "ausente" "o cliente não vê o item Módulos"
[ -f "$JAR_ADMIN" ]     && conferir_corpo "$JAR_ADMIN"     "/dashboard/" '"rc-modulos"' "presente" "a barra do Super Administrador volta à tela"

echo "Telas de gestão (/gestao/)"
# O login vem antes do 404 em `proteger()`: um visitante que tente adivinhar
# áreas recebe sempre o mesmo login, e a rota não revela quais existem.
conferir "" "/gestao/enquetes/" "302 wp-login.php" "o visitante vai ao login"
conferir "" "/gestao/xyz/"      "302 wp-login.php" "área inexistente não se revela ao visitante"
conferir "" "/gestao/moderacao/" "302 wp-login.php" "o visitante não abre a moderação"
for perfil_jar in "Administrador:$JAR_EMPRESAS" "Moderador:$JAR_MODERADOR"; do
  perfil="${perfil_jar%%:*}"
  jar="${perfil_jar#*:}"
  [ -f "$jar" ] || continue
  conferir "$jar" "/gestao/enquetes/"      "200" "o $perfil lista as enquetes"
  conferir "$jar" "/gestao/enquetes/nova/" "200" "o $perfil abre a enquete nova"
  conferir "$jar" "/gestao/foruns/"        "200" "o $perfil lista as categorias do fórum"
  conferir "$jar" "/gestao/foruns/nova/"   "200" "o $perfil abre a categoria nova"
  conferir "$jar" "/gestao/campanhas/"      "200" "o $perfil lista as campanhas"
  conferir "$jar" "/gestao/campanhas/nova/" "200" "o $perfil abre a campanha nova"
  conferir "$jar" "/gestao/xyz/"           "404" "área inexistente é 404"
  conferir_corpo "$jar" "/gestao/enquetes/" '"rc-gestao-enquetes"' "presente" "a barra do $perfil traz Enquetes"
  conferir_corpo "$jar" "/gestao/enquetes/" '"rc-gestao-foruns"'   "presente" "a barra do $perfil traz Categorias do fórum"
  conferir_corpo "$jar" "/gestao/enquetes/" '"rc-gestao-campanhas"' "presente" "a barra do $perfil traz Campanhas"
  conferir "$jar" "/gestao/moderacao/"           "200" "o $perfil abre a fila de avaliações"
  conferir "$jar" "/gestao/moderacao/?aba=forum" "200" "o $perfil abre a fila do fórum"
  conferir_corpo "$jar" "/gestao/enquetes/" '"rc-gestao-moderacao"' "presente" "a barra do $perfil traz Moderação"
done
for perfil_jar in "loja:$JAR_VENDEDOR" "cliente:$JAR_CLIENTE"; do
  perfil="${perfil_jar%%:*}"
  jar="${perfil_jar#*:}"
  [ -f "$jar" ] || continue
  conferir "$jar" "/gestao/enquetes/"      "403" "a $perfil não gere enquetes"
  conferir "$jar" "/gestao/enquetes/nova/" "403" "a $perfil não cria enquete"
  conferir "$jar" "/gestao/foruns/"        "403" "a $perfil não gere categorias"
  conferir "$jar" "/gestao/campanhas/"     "403" "a $perfil não gere campanhas"
  conferir "$jar" "/gestao/moderacao/"     "403" "a $perfil não modera"
done
[ -f "$JAR_VENDEDOR" ] && conferir_corpo "$JAR_VENDEDOR" "/dashboard/" '"rc-gestao-enquetes"' "ausente" "a barra da loja não traz Enquetes"
[ -f "$JAR_VENDEDOR" ] && conferir_corpo "$JAR_VENDEDOR" "/dashboard/" '"rc-gestao-moderacao"' "ausente" "a barra da loja não traz Moderação"

# O `_wpnonce` que antecede o `reconectar_acao` de uma ação, e não o primeiro da
# página: a enquete aberta tem dois formulários — salvar e lixeira —, cada um
# com nonce próprio, e a moldura do Dokan imprime outros.
nonce_da_acao() {
  curl -s -b "$1" "$BASE$2" | tr '<' '\n' |
    awk -v acao="value=\"$3\"" '/name="_wpnonce"/ { n = $0 } /name="reconectar_acao"/ && index($0, acao) { print n; exit }' |
    sed 's/.*value="//;s/".*//'
}

# Envia um formulário da gestão e devolve "código destino".
enviar_gestao() {
  local jar="$1" caminho="$2"
  shift 2
  local argumentos=()
  for campo in "$@"; do
    argumentos+=(--data-urlencode "$campo")
  done
  curl -s -b "$jar" -o /dev/null -w '%{http_code} %{redirect_url}' "${argumentos[@]}" "$BASE$caminho"
}

# O mesmo, em multipart, com um arquivo no campo `arte`. `--form-string` nos
# campos de texto: com `-F`, um valor que comece por `@` ou `<` seria lido como
# caminho de arquivo.
enviar_gestao_com_arte() {
  local jar="$1" caminho="$2" arte="$3"
  shift 3
  local argumentos=()
  for campo in "$@"; do
    argumentos+=(--form-string "$campo")
  done
  curl -s -b "$jar" -o /dev/null -w '%{http_code} %{redirect_url}' "${argumentos[@]}" -F "arte=@$arte" "$BASE$caminho"
}

# Registra um caso cujo resultado foi medido fora de `conferir`.
registrar() {
  local ok="$1" rotulo="$2" descricao="$3"
  total=$((total + 1))
  if [ "$ok" = "sim" ]; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "$rotulo" "$descricao"
  else
    printf '  FALHA %-24s %s\n' "$rotulo" "$descricao"
    falhas=$((falhas + 1))
  fi
}

# O caminho feliz só roda contra o banco local: cada caso cria um registro, e é
# por WP-CLI que ele sai no fim. Contra outro servidor, sobraria lixo lá.
if banco_alcancavel && [ -f "$JAR_MODERADOR" ] && [ -f "$JAR_EMPRESAS" ]; then
  nonce="$(nonce_da_acao "$JAR_MODERADOR" "/gestao/enquetes/nova/" "enquete_salvar")"
  resposta="$(enviar_gestao "$JAR_MODERADOR" "/gestao/enquetes/nova/" \
    "reconectar_acao=enquete_salvar" "_wpnonce=$nonce" \
    "titulo=Verificação automática $(date +%s)" "opcoes[0][texto]=Sim" "opcoes[1][texto]=Não" "estado=draft")"
  id_enquete="$(printf '%s' "$resposta" | sed -n 's#.*/gestao/enquetes/\([0-9]*\)/?aviso=salva.*#\1#p')"
  registrar "$([ -n "$id_enquete" ] && echo sim || echo nao)" "enquete nova" "o Moderador cria a enquete em rascunho (veio: $resposta)"

  if [ -n "$id_enquete" ]; then
    # A recusa vem antes do nonce de quem tem o direito: a loja nem abre a tela
    # para obter um, e o POST dela sem nonce bate na capacidade primeiro.
    resposta="$(enviar_gestao "$JAR_VENDEDOR" "/gestao/enquetes/$id_enquete/" \
      "reconectar_acao=enquete_lixeira" "_wpnonce=invalido")"
    registrar "$([ "${resposta%% *}" = "403" ] && echo sim || echo nao)" "enquete da loja" "a loja não manda enquete para a lixeira (veio: $resposta)"

    nonce="$(nonce_da_acao "$JAR_MODERADOR" "/gestao/enquetes/$id_enquete/" "enquete_lixeira")"
    resposta="$(enviar_gestao "$JAR_MODERADOR" "/gestao/enquetes/$id_enquete/" \
      "reconectar_acao=enquete_lixeira" "_wpnonce=$nonce")"
    registrar "$([[ "$resposta" == 302*"/gestao/enquetes/?aviso=na-lixeira"* ]] && echo sim || echo nao)" "enquete na lixeira" "o Moderador manda a enquete para a lixeira (veio: $resposta)"
    conferir "$JAR_MODERADOR" "/gestao/enquetes/$id_enquete/" "403" "enquete na lixeira não se edita"
    wp_eval "wp_delete_post( $id_enquete, true );" >/dev/null
  fi

  nonce="$(nonce_da_acao "$JAR_EMPRESAS" "/gestao/foruns/nova/" "forum_salvar")"
  resposta="$(enviar_gestao "$JAR_EMPRESAS" "/gestao/foruns/nova/" \
    "reconectar_acao=forum_salvar" "_wpnonce=$nonce" \
    "nome=Verificação automática $(date +%s)" "descricao=Categoria criada por verificar-acessos.sh." "ordem=99")"
  id_forum="$(printf '%s' "$resposta" | sed -n 's#.*/gestao/foruns/\([0-9]*\)/?aviso=criada.*#\1#p')"
  registrar "$([ -n "$id_forum" ] && echo sim || echo nao)" "categoria nova" "o Administrador cria a categoria (veio: $resposta)"

  if [ -n "$id_forum" ]; then
    conferir_corpo "$JAR_VENDEDOR" "/forums/" "$(wp_eval "echo get_the_title( $id_forum );")" "presente" "a categoria nova aparece no fórum"
    wp_eval "wp_delete_post( $id_forum, true );" >/dev/null
  fi

  # Campanha: rascunho sem arte, publicação recusada sem arte, arte que não é
  # imagem recusada, e então a publicação com arte de verdade chegando à home.
  # A descrição é a agulha na home: é o `alt` da faixa.
  marca="$(date +%s)"
  alt_campanha="Arte de verificação automática $marca"
  nonce="$(nonce_da_acao "$JAR_EMPRESAS" "/gestao/campanhas/nova/" "campanha_salvar")"
  resposta="$(enviar_gestao "$JAR_EMPRESAS" "/gestao/campanhas/nova/" \
    "reconectar_acao=campanha_salvar" "_wpnonce=$nonce" \
    "titulo=Verificação automática $marca" "alt=$alt_campanha" "ordem=-99" "estado=draft")"
  id_campanha="$(printf '%s' "$resposta" | sed -n 's#.*/gestao/campanhas/\([0-9]*\)/?aviso=salva.*#\1#p')"
  registrar "$([ -n "$id_campanha" ] && echo sim || echo nao)" "campanha nova" "o Administrador cria a campanha em rascunho, sem arte (veio: $resposta)"

  if [ -n "$id_campanha" ]; then
    caminho="/gestao/campanhas/$id_campanha/"
    nonce="$(nonce_da_acao "$JAR_MODERADOR" "$caminho" "campanha_salvar")"
    resposta="$(enviar_gestao "$JAR_MODERADOR" "$caminho" \
      "reconectar_acao=campanha_salvar" "_wpnonce=$nonce" \
      "titulo=Verificação automática $marca" "alt=$alt_campanha" "ordem=-99" "estado=publish")"
    registrar "$([[ "$resposta" == 302*"$caminho?aviso=erro"* ]] && echo sim || echo nao)" "campanha sem arte" "publicar sem arte é recusado (veio: $resposta)"

    falsa="$(mktemp --suffix=.png)"
    printf '<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>' >"$falsa"
    resposta="$(enviar_gestao_com_arte "$JAR_MODERADOR" "$caminho" "$falsa" \
      "reconectar_acao=campanha_salvar" "_wpnonce=$nonce" \
      "titulo=Verificação automática $marca" "alt=$alt_campanha" "ordem=-99" "estado=publish")"
    rm -f "$falsa"
    registrar "$([[ "$resposta" == 302*"$caminho?aviso=erro"* ]] && echo sim || echo nao)" "campanha arte falsa" "SVG com extensão .png é recusado (veio: $resposta)"

    resposta="$(enviar_gestao_com_arte "$JAR_MODERADOR" "$caminho" "$RAIZ_PROJETO/wp-content/themes/reconectar/assets/img/logo-email.png" \
      "reconectar_acao=campanha_salvar" "_wpnonce=$nonce" \
      "titulo=Verificação automática $marca" "alt=$alt_campanha" "ordem=-99" "estado=publish")"
    registrar "$([[ "$resposta" == 302*"$caminho?aviso=publicada"* ]] && echo sim || echo nao)" "campanha publicada" "o Moderador publica com arte enviada (veio: $resposta)"
    conferir_corpo "" "/" "$alt_campanha" "presente" "a campanha publicada aparece na home"

    resposta="$(enviar_gestao "$JAR_VENDEDOR" "$caminho" \
      "reconectar_acao=campanha_lixeira" "_wpnonce=invalido")"
    registrar "$([ "${resposta%% *}" = "403" ] && echo sim || echo nao)" "campanha da loja" "a loja não manda campanha para a lixeira (veio: $resposta)"

    nonce="$(nonce_da_acao "$JAR_MODERADOR" "$caminho" "campanha_lixeira")"
    resposta="$(enviar_gestao "$JAR_MODERADOR" "$caminho" \
      "reconectar_acao=campanha_lixeira" "_wpnonce=$nonce")"
    registrar "$([[ "$resposta" == 302*"/gestao/campanhas/?aviso=na-lixeira"* ]] && echo sim || echo nao)" "campanha na lixeira" "o Moderador manda a campanha para a lixeira (veio: $resposta)"
    conferir_corpo "" "/" "$alt_campanha" "ausente" "a campanha na lixeira sai da home"
    wp_eval "\$a = get_post_thumbnail_id( $id_campanha ); if ( \$a ) { wp_delete_attachment( \$a, true ); } wp_delete_post( $id_campanha, true );" >/dev/null
  fi

  # Moderação: uma avaliação pendente criada aqui, aprovada pelo Moderador e
  # desaprovada pelo Administrador. Cada decisão confere o status gravado, e o
  # caso de repetição prova isso: aprovar de novo o que já foi aprovado volta
  # com erro, como na disputa entre dois moderadores na mesma fila.
  #
  # O nonce é um só para a lista inteira, e só sai impresso quando há linha na
  # tela. Os casos que esperam recusa por outra razão — repetição, tipo errado —
  # reaproveitam um nonce colhido antes: com a fila vazia, a recusa viria do
  # nonce ausente e o caso passaria sem ter medido nada.
  moderar() {
    local jar="$1" aba="$2" situacao="$3" alvo="$4" decisao="$5" nonce="${6:-}"
    [ -n "$nonce" ] || nonce="$(nonce_da_acao "$jar" "/gestao/moderacao/?aba=$aba&situacao=$situacao" "moderar")"
    enviar_gestao "$jar" "/gestao/moderacao/?aba=$aba&situacao=$situacao" \
      "reconectar_acao=moderar" "_wpnonce=$nonce" \
      "aba=$aba" "situacao=$situacao" "pagenum=1" "alvo=$alvo" "decisao=$decisao"
  }

  id_review="$(wp_eval '$p = get_posts( array( "post_type" => "product", "numberposts" => 1, "fields" => "ids" ) ); if ( $p ) { $c = wp_insert_comment( array( "comment_post_ID" => $p[0], "comment_type" => "review", "comment_approved" => 0, "comment_author" => "Verificação automática", "comment_author_email" => "verificacao@exemplo.invalid", "comment_content" => "Avaliação criada por verificar-acessos.sh." ) ); update_comment_meta( $c, "rating", 4 ); echo $c; }')"
  nonce_moderador=""
  if [ -n "$id_review" ]; then
    nonce_moderador="$(nonce_da_acao "$JAR_MODERADOR" "/gestao/moderacao/" "moderar")"
    resposta="$(moderar "$JAR_MODERADOR" avaliacoes pendentes "$id_review" aprovar "$nonce_moderador")"
    registrar "$([[ "$resposta" == 302*"/gestao/moderacao/"*"aviso=aprovado"* ]] && echo sim || echo nao)" "avaliação aprovada" "o Moderador aprova a avaliação pendente (veio: $resposta)"
    registrar "$([ "$(wp_eval "echo wp_get_comment_status( $id_review );")" = "approved" ] && echo sim || echo nao)" "avaliação no banco" "a aprovação chega ao banco"

    resposta="$(moderar "$JAR_MODERADOR" avaliacoes pendentes "$id_review" aprovar "$nonce_moderador")"
    registrar "$([[ "$resposta" == 302*"aviso=erro"* ]] && echo sim || echo nao)" "avaliação repetida" "aprovar de novo volta com erro (veio: $resposta)"

    resposta="$(moderar "$JAR_EMPRESAS" avaliacoes aprovados "$id_review" desaprovar)"
    registrar "$([[ "$resposta" == 302*"aviso=desaprovado"* ]] && echo sim || echo nao)" "avaliação desaprovada" "o Administrador desaprova a avaliação (veio: $resposta)"

    resposta="$(enviar_gestao "$JAR_VENDEDOR" "/gestao/moderacao/" \
      "reconectar_acao=moderar" "_wpnonce=invalido" "aba=avaliacoes" "situacao=pendentes" "alvo=$id_review" "decisao=aprovar")"
    registrar "$([ "${resposta%% *}" = "403" ] && echo sim || echo nao)" "avaliação da loja" "a loja não aprova avaliação (veio: $resposta)"
    wp_eval "wp_delete_comment( $id_review, true );" >/dev/null
  fi

  # O comentário da Incubadora tem moderação própria, na página dele. A fila só
  # lista avaliação de produto, e um `alvo` forjado com outro tipo é recusado.
  id_comentario="$(wp_eval '$p = get_posts( array( "post_type" => "incubadora_pagina", "numberposts" => 1, "fields" => "ids", "post_status" => "any" ) ); if ( $p ) { echo wp_insert_comment( array( "comment_post_ID" => $p[0], "comment_type" => "rc_incubadora", "comment_approved" => 0, "comment_content" => "Comentário criado por verificar-acessos.sh." ) ); }')"
  if [ -n "$id_comentario" ] && [ -n "$nonce_moderador" ]; then
    resposta="$(moderar "$JAR_MODERADOR" avaliacoes pendentes "$id_comentario" aprovar "$nonce_moderador")"
    registrar "$([ "${resposta%% *}" = "403" ] && echo sim || echo nao)" "comentário da Incubadora" "a fila não aprova comentário da Incubadora (veio: $resposta)"
    wp_eval "wp_delete_comment( $id_comentario, true );" >/dev/null
  fi

  # Fórum: um tópico pendente aprovado pela fila e, já publicado, fechado pelo
  # menu "Moderar" da própria página — pela URL do bbPress, com o nonce lido do
  # HTML que o Moderador recebe.
  id_topico_pendente="$(wp_eval '$f = get_posts( array( "post_type" => "forum", "numberposts" => 1, "fields" => "ids" ) ); if ( $f ) { echo bbp_insert_topic( array( "post_parent" => $f[0], "post_status" => "pending", "post_title" => "Verificação automática " . time(), "post_content" => "Pergunta criada por verificar-acessos.sh." ), array( "forum_id" => $f[0] ) ); }')"
  if [ -n "$id_topico_pendente" ] && [ "$id_topico_pendente" != "0" ]; then
    resposta="$(moderar "$JAR_MODERADOR" forum pendentes "$id_topico_pendente" aprovar)"
    registrar "$([[ "$resposta" == 302*"aba=forum"* && "$resposta" == *"aviso=aprovado"* ]] && echo sim || echo nao)" "tópico aprovado" "o Moderador aprova o tópico pendente (veio: $resposta)"

    caminho_topico="$(wp_eval "echo wp_make_link_relative( get_permalink( $id_topico_pendente ) );")"
    fechar="$(curl -s -b "$JAR_MODERADOR" "$BASE$caminho_topico" | grep -o 'href="[^"]*bbp_toggle_topic_close[^"]*"' | head -1 | sed 's/^href="//;s/"$//;s/&#038;/\&/g')"
    if [ -n "$fechar" ]; then
      curl -s -b "$JAR_MODERADOR" -o /dev/null "$fechar"
    fi
    registrar "$([ "$(wp_eval "echo bbp_is_topic_closed( $id_topico_pendente ) ? 'sim' : 'nao';")" = "sim" ] && echo sim || echo nao)" "tópico fechado" "o Moderador fecha o tópico pelo menu da página"
    conferir_corpo "$JAR_VENDEDOR" "$caminho_topico" "rc-forum-moderacao__menu" "ausente" "a loja não vê o menu Moderar"
    wp_eval "wp_delete_post( $id_topico_pendente, true );" >/dev/null
  fi
fi

# A senha da loja depois que `users.php` fechou: o Administrador manda o link de
# redefinição pela ficha da loja. O aviso aceito é um dos dois, porque o que se
# mede aqui é a permissão, não o servidor de e-mail — sem SMTP no ambiente o
# `wp_mail()` devolve `false` e a ficha mostra o link para copiar. Com SMTP, o
# envio é real e vai para o `exemplo.invalid` da carga, que volta como devolução.
echo "Link de senha da loja (/painel-empresas/)"
if [ -n "$ID_LOJA_SABOR" ] && [ -f "$JAR_EMPRESAS" ]; then
  caminho="/painel-empresas/loja/$ID_LOJA_SABOR/"
  nonce="$(nonce_da_acao "$JAR_EMPRESAS" "$caminho" "loja_enviar_senha")"
  resposta="$(enviar_gestao "$JAR_EMPRESAS" "$caminho" \
    "reconectar_acao=loja_enviar_senha" "_wpnonce=$nonce" "loja_id=$ID_LOJA_SABOR")"
  registrar "$([[ "$resposta" == 302*"aviso=senha-enviada"* || "$resposta" == 302*"aviso=senha-nao-enviada"* ]] && echo sim || echo nao)" "senha da loja" "o Administrador manda o link de senha pela ficha (veio: $resposta)"

  # Moderador e loja batem no portão do painel antes do nonce: nenhum dos dois
  # abre a ficha para obter um.
  for jar_recusado in "$JAR_MODERADOR" "$JAR_VENDEDOR"; do
    [ -f "$jar_recusado" ] || continue
    resposta="$(enviar_gestao "$jar_recusado" "$caminho" \
      "reconectar_acao=loja_enviar_senha" "_wpnonce=invalido" "loja_id=$ID_LOJA_SABOR")"
    registrar "$([ "${resposta%% *}" = "403" ] && echo sim || echo nao)" "senha recusada" "quem não administra lojas não manda o link (veio: $resposta)"
  done
else
  echo "  --    carga de demonstração ausente; link de senha não verificado"
fi

# O endpoint de voto não tem URL de leitura: só responde a POST, e por isso não
# cabe em `conferir`. O caso abaixo prova a primeira das duas travas — o nonce.
# A segunda, a capacidade, vai por WP-CLI mais adiante: um nonce válido não pode
# ser forjado aqui porque `wp_create_nonce()` amarra o valor ao token de sessão
# guardado no cookie, que o WP-CLI não tem. As duas juntas é que fecham o
# endpoint; provar só uma daria a impressão de cobertura que não existe.
echo "Endpoint de voto do fórum"
ID_TOPICO="$(wp_eval '$t = get_posts( array( "post_type" => "topic", "numberposts" => 1, "fields" => "ids" ) ); echo $t ? $t[0] : "";')"
if [ -n "$ID_TOPICO" ] && [ -f "$JAR_CLIENTE" ]; then
  # Os dois perfis, e não só o cliente. Antes da exceção de `admin-post.php` em
  # `bloquear_area_administrativa()`, os dois recebiam 302 para a própria área:
  # o cliente para `/my-account/` e o vendedor para `/dashboard/`. O 302 do
  # cliente parecia prova de que a trava funcionava, e era o contrário — ninguém
  # alcançava o endpoint, nem quem devia. Testar só o lado da negação teria
  # deixado o voto quebrado com o script verde.
  for perfil_jar in "cliente:$JAR_CLIENTE" "vendedor:$JAR_VENDEDOR"; do
    perfil="${perfil_jar%%:*}"
    jar="${perfil_jar#*:}"
    # `curl -b` com caminho inexistente não falha: trata o argumento como uma
    # string de cookies e manda a requisição deslogada, que também devolve 403 —
    # um caso verde sem ter testado ninguém.
    [ -f "$jar" ] || continue
    codigo="$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' \
      --data-urlencode "action=reconectar_votar" \
      --data-urlencode "conteudo=$ID_TOPICO" \
      --data-urlencode "sentido=1" \
      --data-urlencode "_wpnonce=invalido" \
      "$BASE/wp-admin/admin-post.php")"
    total=$((total + 1))
    if [ "$codigo" = "403" ]; then
      [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "admin-post.php" "voto sem nonce recusado ($perfil)"
    else
      printf '  FALHA %-24s %s: esperado 403, veio %s\n' "admin-post.php" "$perfil" "$codigo"
      falhas=$((falhas + 1))
    fi
  done
else
  echo "  --    carga de demonstração ausente; endpoint de voto não verificado"
fi

# Criar pergunta: o caso que faltava, e que custou um bug em produção de
# demonstração. A pergunta era gravada — então qualquer teste que só conferisse
# o banco passaria —, mas o `wp_safe_redirect()` do bbPress falhava com "headers
# already sent" porque um aviso de depreciação do BuddyPress já tinha impresso
# no corpo da resposta. O usuário ficava numa tela de erros, sem nunca ver o
# tópico que acabara de criar.
#
# Por isso o caso mede as duas coisas: o 302, que prova que o redirect
# aconteceu, e a ausência de saída de depuração no corpo, que prova o porquê.
echo "Criação de pergunta no fórum"
ID_CATEGORIA="$(wp_eval '$f = get_posts( array( "post_type" => "forum", "numberposts" => 1, "fields" => "ids" ) ); echo $f ? $f[0] : "";')"
if [ -n "$ID_CATEGORIA" ] && [ -f "$JAR_VENDEDOR" ]; then
  url_categoria="$(wp_eval "echo get_permalink( $ID_CATEGORIA );")"
  titulo="Verificação automática $(date +%s)"
  corpo_form="$(curl -s -b "$JAR_VENDEDOR" "$url_categoria")"
  # O `_wpnonce` do formulário de novo tópico, e não o primeiro da página: a
  # busca do tema e a barra de administração também imprimem um campo com esse
  # nome, e pegar o errado devolveria 200 com "falha de segurança" — um caso
  # vermelho que não seria o defeito que se quer medir.
  nonce="$(printf '%s' "$corpo_form" | tr '>' '>\n' | sed -n '/id="new-post"/,/<\/form/p' |
    grep -o 'name="_wpnonce" value="[^"]*"' | head -1 | sed 's/.*value="//;s/"$//')"

  if [ -z "$nonce" ]; then
    printf '  FALHA %-24s %s\n' "novo tópico" "formulário de pergunta não encontrado em $url_categoria"
    falhas=$((falhas + 1))
    total=$((total + 1))
  else
    resposta="$(curl -s -b "$JAR_VENDEDOR" -w '\n%{http_code}' \
      --data-urlencode "action=bbp-new-topic" \
      --data-urlencode "bbp_topic_title=$titulo" \
      --data-urlencode "bbp_topic_content=Pergunta criada por verificar-acessos.sh; é removida ao fim do teste." \
      --data-urlencode "bbp_forum_id=$ID_CATEGORIA" \
      --data-urlencode "_wpnonce=$nonce" \
      --data-urlencode "_wp_http_referer=${url_categoria#"$BASE"}" \
      "$url_categoria")"
    codigo="$(printf '%s' "$resposta" | tail -1)"
    corpo="$(printf '%s' "$resposta" | sed '$d')"

    total=$((total + 1))
    if [ "$codigo" = "302" ]; then
      [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "novo tópico" "pergunta salva e redirecionada"
    else
      printf '  FALHA %-24s esperado 302, veio %s\n' "novo tópico" "$codigo"
      falhas=$((falhas + 1))
    fi

    total=$((total + 1))
    if printf '%s' "$corpo" | grep -qiE 'Deprecated|headers already sent|Warning:'; then
      printf '  FALHA %-24s %s\n' "novo tópico" "saída de depuração no corpo da resposta"
      falhas=$((falhas + 1))
    else
      [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "novo tópico" "resposta sem saída de depuração"
    fi

    # A limpeza é do próprio teste: sem ela, cada execução deixaria uma pergunta
    # a mais no fórum da demonstração.
    removidos="$(wp_eval "
      \$t = get_posts( array( 'post_type' => 'topic', 'post_status' => 'any', 'numberposts' => -1, 'fields' => 'ids', 's' => '$titulo' ) );
      \$n = 0;
      foreach ( \$t as \$id ) {
        if ( get_the_title( \$id ) === '$titulo' ) { wp_delete_post( \$id, true ); \$n++; }
      }
      echo \$n;")"
    total=$((total + 1))
    if [ "$removidos" = "1" ]; then
      [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "novo tópico" "pergunta de teste removida"
    else
      printf '  FALHA %-24s esperava remover 1 pergunta de teste, removeu %s\n' "novo tópico" "${removidos:-0}"
      falhas=$((falhas + 1))
    fi
  fi
else
  echo "  --    nenhuma categoria de fórum; criação de pergunta não verificada"
fi

# Os endpoints de escrita da Incubadora só respondem a POST e devolvem JSON, por
# isso não cabem em `conferir`. Cada caso confere o status **e** o `codigo` do
# corpo: os três perfis barrados recebem 401 ou 403, e um 403 sozinho não diria
# qual trava respondeu. É o `codigo` que prova a ordem dos portões — loja e
# cliente param em `capacidade`, antes do nonce que nunca recebem; o moderador
# passa pela capacidade e para em `nonce`. Se a ordem se invertesse, os dois
# primeiros passariam a responder `nonce`, e um teste só de status seguiria
# verde.
#
# O GET existe porque `admin-post.php` dispara a ação também por GET, lendo
# `action` de `$_REQUEST`: sem a trava de método, um link ou uma imagem numa
# página gravaria em nome de quem a abrisse.
#
# O caminho feliz não cabe aqui — o nonce que o WP-CLI gera não vale no
# servidor — e vai por WP-CLI no fim do script.
conferir_escrita() {
  local jar="$1" metodo="$2" acao="$3" esperado="$4" codigo_json="$5" descricao="$6"
  local argumentos=( -s -w '\n%{http_code}' )
  [ -n "$jar" ] && argumentos+=( -b "$jar" )

  local resposta
  if [ "$metodo" = "GET" ]; then
    resposta="$(curl "${argumentos[@]}" "$BASE/wp-admin/admin-post.php?action=reconectar_incubadora_$acao")"
  else
    resposta="$(curl "${argumentos[@]}" \
      --data-urlencode "action=reconectar_incubadora_$acao" \
      --data-urlencode "pagina=1" \
      --data-urlencode "titulo=Forjado" \
      --data-urlencode "_wpnonce=invalido" \
      "$BASE/wp-admin/admin-post.php")"
  fi

  local codigo corpo
  codigo="$(printf '%s' "$resposta" | tail -1)"
  corpo="$(printf '%s' "$resposta" | sed '$d')"

  total=$((total + 1))
  if [ "$codigo" = "$esperado" ] && [[ "$corpo" == *"\"codigo\":\"$codigo_json\""* ]]; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "$acao" "$descricao"
    return 0
  fi

  printf '  FALHA %-24s %s: esperado %s %s, veio %s %.80s\n' "$acao" "$descricao" "$esperado" "$codigo_json" "$codigo" "$corpo"
  falhas=$((falhas + 1))
  return 1
}

echo "Escrita da Incubadora por HTTP"
if [ -f "$JAR_CLIENTE" ] && [ -f "$JAR_VENDEDOR" ] && [ -f "$JAR_MODERADOR" ]; then
  for acao in salvar criar mover excluir enviar restaurar; do
    conferir_escrita ""               POST "$acao" 401 login      "visitante é mandado entrar"
    conferir_escrita "$JAR_CLIENTE"   POST "$acao" 403 capacidade "cliente barrado pela capacidade"
    conferir_escrita "$JAR_VENDEDOR"  POST "$acao" 403 capacidade "loja barrada pela capacidade"
    conferir_escrita "$JAR_MODERADOR" POST "$acao" 403 nonce      "moderador sem nonce barrado"
    conferir_escrita "$JAR_MODERADOR" GET  "$acao" 405 metodo     "GET não grava"
  done
else
  echo "  --    sessões de cliente, loja ou moderador ausentes; escrita não verificada"
fi

# A resposta a uma solicitação de serviço grava no pedido e manda e-mail ao
# cliente, então a rota precisa recusar quem não é a loja dona. Por HTTP só a
# primeira camada é alcançável: o nonce leva o id do pedido, e o servidor só o
# emite no detalhe que a própria loja abre — com nonce forjado, todo perfil
# para nele. A trava de propriedade, que é a que vale se o nonce vazar, vai por
# WP-CLI no fim do script.
#
# O visitante recebe 400 e não 403: não há `admin_post_nopriv_` registrado, e o
# `admin-post.php` morre antes de chegar ao handler.
conferir_resposta_servico() {
  local jar="$1" metodo="$2" esperado="$3" descricao="$4"
  local argumentos=( -s -o /dev/null -w '%{http_code}' )
  [ -n "$jar" ] && argumentos+=( -b "$jar" )

  local codigo
  if [ "$metodo" = "GET" ]; then
    codigo="$(curl "${argumentos[@]}" "$BASE/wp-admin/admin-post.php?action=reconectar_responder_servico&pedido=1")"
  else
    codigo="$(curl "${argumentos[@]}" \
      --data-urlencode "action=reconectar_responder_servico" \
      --data-urlencode "pedido=1" \
      --data-urlencode "_wpnonce=invalido" \
      --data-urlencode "tipo=valor" \
      --data-urlencode "valor=1" \
      --data-urlencode "mensagem=Forjado" \
      "$BASE/wp-admin/admin-post.php")"
  fi

  total=$((total + 1))
  if [ "$codigo" = "$esperado" ]; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "servico $metodo" "$descricao"
    return 0
  fi

  printf '  FALHA %-24s %s: esperado %s, veio %s\n' "servico $metodo" "$descricao" "$esperado" "$codigo"
  falhas=$((falhas + 1))
  return 1
}

echo "Resposta a solicitação de serviço por HTTP"
conferir_resposta_servico "" POST 400 "visitante não alcança o handler"
if [ -f "$JAR_CLIENTE" ] && [ -f "$JAR_VENDEDOR" ] && [ -f "$JAR_MODERADOR" ]; then
  conferir_resposta_servico "$JAR_CLIENTE"   POST 403 "cliente sem nonce barrado"
  conferir_resposta_servico "$JAR_VENDEDOR"  POST 403 "loja sem nonce barrada"
  conferir_resposta_servico "$JAR_MODERADOR" POST 403 "moderador sem nonce barrado"
  conferir_resposta_servico "$JAR_VENDEDOR"  GET  403 "link solto não responde em nome da loja"
else
  echo "  --    sessões de cliente, loja ou moderador ausentes; resposta de serviço não verificada"
fi

caminho_incubadora="$(wp_eval '
  $p = get_posts( array( "post_type" => "incubadora_pagina", "post_status" => "publish", "numberposts" => 1, "fields" => "ids" ) );
  echo $p ? wp_parse_url( get_permalink( $p[0] ), PHP_URL_PATH ) : "";')"

# A leitura é do módulo, não do login: Loja, Administrador, Moderador e Super
# Administrador leem; o cliente volta à home, e o visitante vai ao login. A home
# é conferida por inteiro (`=`), porque um trecho de URL aceitaria também o
# login — que para o cliente seria um laço.
echo "Leitura da Incubadora (só para quem tem o módulo)"
if [ -n "$caminho_incubadora" ] && [ -f "$JAR_CLIENTE" ] && [ -f "$JAR_VENDEDOR" ] && [ -f "$JAR_MODERADOR" ]; then
  conferir ""               "$caminho_incubadora" "302 wp-login.php" "visitante é mandado entrar"
  conferir "$JAR_CLIENTE"   "$caminho_incubadora" "302 =$BASE/"      "cliente volta à home"
  conferir "$JAR_CLIENTE"   "/incubadora/"        "302 =$BASE/"      "cliente volta à home pela âncora"
  conferir "$JAR_VENDEDOR"  "$caminho_incubadora" "200"              "loja lê"
  conferir "$JAR_MODERADOR" "$caminho_incubadora" "200"              "moderador lê"
  conferir_corpo "$JAR_CLIENTE"   "/" 'href="'"$BASE"'/incubadora/"' "ausente"  "cliente sem a Incubadora no menu"
  conferir_corpo "$JAR_MODERADOR" "/" 'href="'"$BASE"'/incubadora/"' "presente" "moderador com a Incubadora no menu"
else
  echo "  --    nenhuma página publicada na Incubadora, ou sessões ausentes; leitura não verificada"
fi

# O editor é uma camada por cima da leitura, e a camada inteira — script, nonce,
# rota — só pode chegar a quem escreve. O nonce no HTML da loja não abriria
# a escrita sozinho, porque a capacidade é conferida antes dele; mas é a
# segunda trava, e esta linha é o que avisa no dia em que ela ficar sozinha.
# A agulha é o nome do objeto de dados, que só sai junto do script.
echo "Editor da Incubadora (só para quem escreve)"
if [ -n "$caminho_incubadora" ] && [ -f "$JAR_VENDEDOR" ] && [ -f "$JAR_MODERADOR" ]; then
  conferir_corpo "$JAR_MODERADOR" "$caminho_incubadora" "reconectarIncubadoraEditor" "presente" "moderador recebe o editor"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora" "reconectarIncubadoraEditor" "ausente"  "loja só lê"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora" 'data-rc-incubadora="editar"' "ausente" "loja sem o botão Editar"
  conferir_corpo "$JAR_MODERADOR" "$caminho_incubadora" "tinymce.min.js" "ausente" "o TinyMCE só carrega no clique"
  conferir_corpo "$JAR_MODERADOR" "$caminho_incubadora" "reconectarIncubadoraArvore" "presente" "moderador recebe a árvore interativa"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora" "reconectarIncubadoraArvore" "ausente"  "loja sem a árvore interativa"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora" 'data-rc-incubadora="mover"' "ausente" "loja sem o botão Mover"
else
  echo "  --    nenhuma página publicada na Incubadora, ou sessões ausentes; editor não verificado"
fi

# O histórico mora no mesmo endereço da página, sob `?historico=1` e
# `?versao=<ID>`. Para quem não edita, os dois parâmetros não existem: a
# resposta é a página atual, com 200, e não um 403 — que confirmaria a quem
# só lê que há uma versão com aquele ID. A agulha é a faixa da versão antiga
# e o título da lista, que só saem nos dois modos.
#
# A versão vem da última revisão da página; sem nenhuma, `wp_save_post_revision()`
# grava a primeira, para que a contagem de casos não dependa do estado do banco.
echo "Histórico da Incubadora (só para quem edita)"
versao_incubadora="$(wp_eval '
  $p = get_posts( array( "post_type" => "incubadora_pagina", "post_status" => "publish", "numberposts" => 1, "fields" => "ids" ) );
  if ( $p ) { $r = wp_get_post_revisions( $p[0], array( "posts_per_page" => 1 ) ); echo $r ? key( $r ) : (int) wp_save_post_revision( $p[0] ); }')"
if [ -n "$caminho_incubadora" ] && [ -n "$versao_incubadora" ] && [ "$versao_incubadora" != "0" ] && [ -f "$JAR_CLIENTE" ] && [ -f "$JAR_VENDEDOR" ] && [ -f "$JAR_MODERADOR" ]; then
  conferir_corpo "$JAR_MODERADOR" "$caminho_incubadora" '?historico=1"' "presente" "moderador recebe o link Histórico"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora" '?historico=1"' "ausente"  "loja sem o link Histórico"
  conferir_corpo "$JAR_MODERADOR" "$caminho_incubadora?historico=1" "rc-incubadora__versoes" "presente" "moderador vê a lista de versões"
  conferir "$JAR_CLIENTE"   "$caminho_incubadora?historico=1" "302 =$BASE/" "cliente volta à home pelo histórico"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora?historico=1" "rc-incubadora__versoes" "ausente"  "loja recebe a página, não a lista"
  conferir_corpo "$JAR_MODERADOR" "$caminho_incubadora?versao=$versao_incubadora" "rc-incubadora__faixa" "presente" "moderador vê a versão"
  conferir "$JAR_CLIENTE"   "$caminho_incubadora?versao=$versao_incubadora" "302 =$BASE/" "cliente volta à home pela versão"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora?versao=$versao_incubadora" "rc-incubadora__faixa" "ausente"  "loja recebe a página atual"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora?versao=$versao_incubadora" "incubadora-historico.js" "ausente" "loja sem o script de restaurar"
  conferir "$JAR_VENDEDOR"  "$caminho_incubadora?versao=999999999" "200" "versão inexistente não vaza à loja"
  conferir "$JAR_MODERADOR" "$caminho_incubadora?versao=999999999" "404" "versão inexistente é 404 a quem edita"
  conferir ""               "$caminho_incubadora?historico=1"      "302 wp-login.php" "visitante é mandado entrar"
else
  echo "  --    nenhuma página publicada na Incubadora, ou sessões ausentes; histórico não verificado"
fi

# Vídeo, avaliação e comentários: três capacidades em jogo, e a tela é o que
# denuncia a troca de uma pela outra. A loja comenta e avalia, mas o vídeo e a
# moderação são de quem gere a Incubadora. O cliente nem chega à página — ver
# "Leitura da Incubadora" —, e por isso não tem caso aqui; as recusas dele no
# transporte seguem em "Interação na Incubadora por HTTP".
echo "Interação na Incubadora (vídeo, avaliação e comentários)"
if [ -n "$caminho_incubadora" ] && [ -f "$JAR_CLIENTE" ] && [ -f "$JAR_VENDEDOR" ] && [ -f "$JAR_MODERADOR" ]; then
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora" "rc-comentarios__form--novo"   "presente" "loja comenta"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora" "rc-avaliacao__form"           "presente" "loja avalia"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora" "rc-incubadora__form-video"    "ausente"  "loja sem o formulário de vídeo"
  conferir_corpo "$JAR_VENDEDOR"  "$caminho_incubadora" "rc-comentario__moderar"       "ausente"  "loja sem ocultar comentário"
  conferir_corpo "$JAR_MODERADOR" "$caminho_incubadora" "rc-incubadora__form-video"    "presente" "moderador define o vídeo"
else
  echo "  --    nenhuma página publicada na Incubadora, ou sessões ausentes; interação não verificada"
fi

# As quatro ações respondem por `wp_die()`, em HTML — o formulário funciona sem
# script, e quem o envia volta por redirecionamento. Por isso a agulha é a
# mensagem de cada trava, e não um `codigo` em JSON: as quatro são distintas, e
# é o texto que prova **qual** portão respondeu. Um 403 sozinho não separaria a
# capacidade do nonce, e o nonce inválido aqui é de propósito — sem ele, o caso
# do moderador mediria uma gravação de verdade.
conferir_interacao() {
  local jar="$1" metodo="$2" acao="$3" esperado="$4" agulha="$5" descricao="$6"
  local argumentos=( -s -w '\n%{http_code}' )
  [ -n "$jar" ] && argumentos+=( -b "$jar" )

  local resposta
  if [ "$metodo" = "GET" ]; then
    resposta="$(curl "${argumentos[@]}" "$BASE/wp-admin/admin-post.php?action=reconectar_incubadora_$acao")"
  else
    resposta="$(curl "${argumentos[@]}" \
      --data-urlencode "action=reconectar_incubadora_$acao" \
      --data-urlencode "pagina=1" \
      --data-urlencode "comentario=1" \
      --data-urlencode "texto=Forjado" \
      --data-urlencode "video=https://youtu.be/5JxN3ELqo9I" \
      --data-urlencode "_wpnonce=invalido" \
      "$BASE/wp-admin/admin-post.php")"
  fi

  local codigo corpo
  codigo="$(printf '%s' "$resposta" | tail -1)"
  corpo="$(printf '%s' "$resposta" | sed '$d')"

  total=$((total + 1))
  if [ "$codigo" = "$esperado" ] && [[ "$corpo" == *"$agulha"* ]]; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "$acao" "$descricao"
    return 0
  fi

  printf '  FALHA %-24s %s: esperado %s "%s", veio %s\n' "$acao" "$descricao" "$esperado" "$agulha" "$codigo"
  falhas=$((falhas + 1))
  return 1
}

echo "Interação na Incubadora por HTTP"
if [ -f "$JAR_CLIENTE" ] && [ -f "$JAR_VENDEDOR" ] && [ -f "$JAR_MODERADOR" ]; then
  sessao="Sua sessão expirou"
  capacidade="Você não tem permissão para esta ação na Incubadora"
  nonce="O formulário expirou"
  metodo="Esta ação só aceita envio de formulário"

  for acao in video avaliar comentar moderar; do
    conferir_interacao ""               POST "$acao" 401 "$sessao" "visitante é mandado entrar"
    conferir_interacao "$JAR_MODERADOR" GET  "$acao" 405 "$metodo" "GET não grava"
    conferir_interacao "$JAR_MODERADOR" POST "$acao" 403 "$nonce"  "moderador sem nonce barrado"
  done

  # A linha que separa os perfis: comentar e avaliar são da comunidade, o vídeo
  # é de quem gere. A loja passa da capacidade nas duas primeiras e para no
  # nonce — se parasse em `capacidade`, a comunidade teria perdido a voz; se o
  # cliente parasse no nonce, teria ganho. `moderar` também é da comunidade no
  # transporte, porque quem comentou exclui o próprio comentário: ocultar e
  # excluir o alheio a operação recusa, e isso se mede por WP-CLI, no fim.
  conferir_interacao "$JAR_CLIENTE"  POST comentar 403 "$capacidade" "cliente não comenta"
  conferir_interacao "$JAR_CLIENTE"  POST avaliar  403 "$capacidade" "cliente não avalia"
  conferir_interacao "$JAR_VENDEDOR" POST comentar 403 "$nonce"      "loja passa da capacidade ao comentar"
  conferir_interacao "$JAR_VENDEDOR" POST avaliar  403 "$nonce"      "loja passa da capacidade ao avaliar"
  conferir_interacao "$JAR_VENDEDOR" POST video    403 "$capacidade" "loja não define o vídeo"
  conferir_interacao "$JAR_VENDEDOR" POST moderar  403 "$nonce"      "loja passa da capacidade ao moderar"
  conferir_interacao "$JAR_CLIENTE"  POST moderar  403 "$capacidade" "cliente não modera"
  conferir_interacao "$JAR_CLIENTE"  POST video    403 "$capacidade" "cliente não define o vídeo"
else
  echo "  --    sessões de cliente, loja ou moderador ausentes; interação não verificada"
fi

# A busca lê o mesmo conjunto que a árvore, e o vazamento que importa é o do
# rascunho: o título e o trecho sairiam na lista para quem não pode abrir a
# página. O par criado aqui é um rascunho e uma filha **publicada** sob ele —
# a filha é o caso que um `post_status = publish` sozinho deixaria passar,
# porque ela está publicada e é 404 ao cliente.
#
# A palavra é aleatória para que nenhuma página real case com ela; o par sai
# no fim, com ou sem falha.
echo "Busca na Incubadora"
palavra_busca="rcbusca$(date +%s)"
par_busca="$(wp_eval '
  $mae = wp_insert_post( array( "post_type" => "incubadora_pagina", "post_status" => "draft", "post_title" => "Verificação da busca", "post_content" => "<p>'"$palavra_busca"' no rascunho</p>" ) );
  $filha = $mae ? wp_insert_post( array( "post_type" => "incubadora_pagina", "post_status" => "publish", "post_parent" => $mae, "post_title" => "Verificação da busca, filha", "post_content" => "<p>'"$palavra_busca"' na filha</p>" ) ) : 0;
  echo $mae && $filha ? "$mae $filha" : "";')"
if [ -n "$par_busca" ] && [ -f "$JAR_CLIENTE" ] && [ -f "$JAR_VENDEDOR" ] && [ -f "$JAR_MODERADOR" ]; then
  conferir ""               "/incubadora/?q=$palavra_busca" "302 wp-login.php" "visitante é mandado entrar"
  conferir "$JAR_CLIENTE"   "/incubadora/?q=$palavra_busca" "302 =$BASE/" "cliente volta à home pela busca"
  conferir "$JAR_VENDEDOR"  "/incubadora/?q=$palavra_busca" "200" "a âncora com busca não redireciona"
  conferir_corpo "$JAR_MODERADOR" "/incubadora/?q=$palavra_busca" "2 páginas encontradas" "presente" "moderador acha o rascunho e a filha"
  conferir_corpo "$JAR_VENDEDOR"  "/incubadora/?q=$palavra_busca" "Nenhuma página encontrada" "presente" "loja não acha nenhuma das duas"
  conferir_corpo "$JAR_VENDEDOR"  "/incubadora/?q=$palavra_busca" "Verificação da busca" "ausente" "nem o título vaza à loja"
  conferir_corpo "$JAR_VENDEDOR"  "/incubadora/?q=ab" "Escreva ao menos 3 caracteres" "presente" "busca curta pede mais texto"
  conferir_corpo "$JAR_VENDEDOR"  "/incubadora/?q=%3Cscript%3Ealert(1)%3C%2Fscript%3E" "<script>alert(1)" "ausente" "texto buscado não volta como marcação"
else
  echo "  --    sessões ausentes, ou o par de teste não foi criado; busca não verificada"
fi
[ -n "$par_busca" ] && wp_eval 'foreach ( explode( " ", "'"$par_busca"'" ) as $id ) { wp_delete_post( (int) $id, true ); }' >/dev/null

# Arquivos da Incubadora. A pasta fica dentro de `uploads/`, que o Apache
# serve sem passar pelo WordPress: o acesso direto tem de bater no `.htaccess`
# (403), e a única entrada é a rota autoral, que exige login. Os cabeçalhos
# contam tanto quanto o status — sem `nosniff` e sem a CSP com `sandbox`, um
# arquivo que passasse pela conferência de tipo ainda poderia ser
# interpretado como página no domínio da plataforma.
#
# O arquivo de teste é gravado por WP-CLI, como o moderador, porque o nonce
# do CLI não vale no navegador; a recusa por tamanho vai por HTTP, porque é
# exatamente o caso em que o PHP descarta o corpo antes de o WordPress ver.
conferir_cabecalho() {
  local jar="$1" caminho="$2" agulha="$3" descricao="$4"
  local cabecalhos

  cabecalhos="$(curl -s -D - -o /dev/null -b "$jar" "$BASE$caminho" | tr -d '\r')"

  total=$((total + 1))
  if printf '%s' "$cabecalhos" | grep -qi -- "$agulha"; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "arquivo" "$descricao"
    return 0
  fi

  printf '  FALHA %-24s %s: cabeçalho "%s" ausente\n' "arquivo" "$descricao" "$agulha"
  falhas=$((falhas + 1))
  return 1
}

echo "Arquivos da Incubadora"
arquivo_teste=""
if [ -f "$JAR_CLIENTE" ] && [ -f "$JAR_VENDEDOR" ] && [ -f "$JAR_MODERADOR" ] && banco_alcancavel; then
  arquivo_teste="$( ( cd "$RAIZ_PROJETO" && docker compose run --rm wpcli wp --user=demo-moderador eval '
    $p = get_posts( array( "post_type" => "incubadora_pagina", "post_status" => "publish", "numberposts" => 1 ) );
    if ( ! $p ) { return; }
    $t = wp_tempnam( "rc-acessos.png" );
    $i = imagecreatetruecolor( 8, 8 );
    imagepng( $i, $t );
    $r = Reconectar_Incubadora_Arquivos::guardar( $p[0], $t, "acessos.png" );
    wp_delete_file( $t );
    echo is_wp_error( $r ) ? "" : $r["arquivo"];' 2>/dev/null ) | tail -1 | tr -d '\r' )"
fi

if [ -n "$arquivo_teste" ]; then
  rota_arquivo="/wp-admin/admin-post.php?action=reconectar_incubadora_arquivo&arquivo=$arquivo_teste"
  conferir ""               "/wp-content/uploads/reconectar-incubadora/$arquivo_teste" "403" "acesso direto à pasta barrado"
  conferir ""               "$rota_arquivo" "401" "visitante não baixa"
  conferir "$JAR_CLIENTE"   "$rota_arquivo" "403" "cliente não baixa"
  conferir "$JAR_VENDEDOR"  "$rota_arquivo" "200" "loja logada baixa"
  conferir_cabecalho "$JAR_VENDEDOR" "$rota_arquivo" "^content-type: image/png" "tipo vem do arquivo"
  conferir_cabecalho "$JAR_VENDEDOR" "$rota_arquivo" "^x-content-type-options: nosniff" "navegador não adivinha o tipo"
  conferir_cabecalho "$JAR_VENDEDOR" "$rota_arquivo" "^content-security-policy: .*sandbox" "arquivo aberto em sandbox"
  conferir "$JAR_VENDEDOR"  "/wp-admin/admin-post.php?action=reconectar_incubadora_arquivo&arquivo=00000000000000000000000000000000.png" "404" "nome válido inexistente"
  conferir "$JAR_VENDEDOR"  "/wp-admin/admin-post.php?action=reconectar_incubadora_arquivo&arquivo=..%2F..%2F..%2Fwp-config.php" "404" "caminho fora da pasta recusado"

  total=$((total + 1))
  codigo_post="$(curl -s -o /dev/null -w '%{http_code}' -b "$JAR_VENDEDOR" -X POST "$BASE$rota_arquivo")"
  if [ "$codigo_post" = "405" ]; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "arquivo" "POST não entrega"
  else
    printf '  FALHA %-24s POST não entrega: esperado 405, veio %s\n' "arquivo" "$codigo_post"
    falhas=$((falhas + 1))
  fi

  ( cd "$RAIZ_PROJETO" && docker compose run --rm wpcli wp eval '
    $n = "'"$arquivo_teste"'";
    wp_delete_file( Reconectar_Incubadora_Arquivos::diretorio() . "/" . $n );
    $p = get_posts( array( "post_type" => "incubadora_pagina", "post_status" => "any", "numberposts" => -1, "fields" => "ids" ) );
    foreach ( $p as $id ) {
      foreach ( get_post_meta( $id, Reconectar_Incubadora_Arquivos::META ) as $r ) {
        if ( isset( $r["arquivo"] ) && $n === $r["arquivo"] ) { delete_post_meta( $id, Reconectar_Incubadora_Arquivos::META, $r ); }
      }
    }' >/dev/null 2>&1 )
else
  echo "  --    nenhuma página publicada, sessões ausentes ou banco fora de alcance; entrega não verificada"
fi

# Acima de `post_max_size` o PHP descarta `$_POST` e `$_FILES` inteiros — o
# nonce some junto, e sem a conferência de tamanho antes dele a pessoa leria
# "link expirado" por ter enviado um arquivo grande. A ação vai na URL, que é
# o único lugar de onde ela sobrevive.
if [ -f "$JAR_MODERADOR" ]; then
  corpo_grande="$(mktemp)"
  head -c 9437184 /dev/zero > "$corpo_grande"
  resposta_grande="$(curl -s -w '\n%{http_code}' -b "$JAR_MODERADOR" \
    -F "action=reconectar_incubadora_enviar" -F "pagina=1" -F "arquivo=@$corpo_grande;filename=grande.png" \
    "$BASE/wp-admin/admin-post.php?action=reconectar_incubadora_enviar")"
  rm -f "$corpo_grande"

  total=$((total + 1))
  if [ "$(printf '%s' "$resposta_grande" | tail -1)" = "413" ] && [[ "$resposta_grande" == *'"codigo":"tamanho"'* ]]; then
    [ "$verboso" = "sim" ] && printf '  ok    %-24s %s\n' "enviar" "corpo acima do teto explica o tamanho"
  else
    printf '  FALHA %-24s corpo acima do teto: esperado 413 tamanho, veio %.80s\n' "enviar" "$resposta_grande"
    falhas=$((falhas + 1))
  fi
fi

rm -f "$JAR_CLIENTE" "$JAR_VENDEDOR" "$JAR_EMPRESAS" "$JAR_MODERADOR" "$JAR_ADMIN"

# O isolamento entre vendedores não tem URL fixa: depende de qual produto
# pertence a quem. Vai por WP-CLI, e nas duas direções — uma trava que negasse
# tudo passaria num teste que só verifica a negação.
echo "Isolamento entre vendedores"
if banco_alcancavel; then
  saida="$(cd "$RAIZ_PROJETO" && docker compose run --rm wpcli wp eval '
    $a = get_user_by( "login", "demo-sabor-da-terra" );
    $b = get_user_by( "login", "demo-bem-viver" );
    if ( ! $a || ! $b ) { echo "sem-dados\n"; exit; }
    $alheio = get_posts( array( "post_type" => "product", "author" => $b->ID, "numberposts" => 1 ) );
    $proprio = get_posts( array( "post_type" => "product", "author" => $a->ID, "numberposts" => 1 ) );
    if ( ! $alheio || ! $proprio ) { echo "sem-dados\n"; exit; }
    wp_set_current_user( $a->ID );
    printf( "%s %s\n",
      current_user_can( "edit_post", $alheio[0]->ID ) ? "FALHA" : "ok",
      current_user_can( "edit_post", $proprio[0]->ID ) ? "ok" : "FALHA"
    );' 2>/dev/null | tail -1)"

  case "$saida" in
    "ok ok")
      total=$((total + 2))
      [ "$verboso" = "sim" ] && {
        echo "  ok    produto de outro         negado"
        echo "  ok    produto próprio          permitido"
      }
      ;;
    sem-dados)
      echo "  --    carga de demonstração ausente; isolamento não verificado"
      ;;
    *)
      total=$((total + 2))
      echo "  FALHA isolamento: '$saida' (esperado 'ok ok' = nega o alheio, permite o próprio)"
      falhas=$((falhas + 1))
      ;;
  esac
else
  echo "  --    banco fora de alcance (sem Docker Compose, ou BASE fora de localhost); isolamento não verificado"
fi

# As travas de URL acima provam que o painel técnico está fechado hoje. Este
# bloco prova o motivo: o papel não tem as capacidades que abririam aquelas
# portas. A diferença importa porque um redirecionamento é conveniência de
# interface — quem de fato barra é a capacidade ausente, e é ela que uma
# regressão em `sincronizar_capacidades()` concederia sem que nenhuma URL mudasse
# de código.
#
# O caso do produto é o alcance decidido para este ator: consulta, não edição.
# Ele administra o vendedor da Sabor da Terra e ainda assim não pode editar um
# produto dele.
#
# `reconectar_acessar_wp_admin` abre a lista porque é a porta: foi por ela, e
# não por `manage_options`, que os dois papéis entraram no `/wp-admin` até a
# versão 9 das capacidades. `manage_options` devolveria a instalação de plugins
# — `restringir_gestao_da_tecnologia()` exige exatamente ela —, e
# `manage_woocommerce` abriria as listagens de produto e pedido de **todas** as
# lojas, desfazendo em silêncio o isolamento por empresa.
#
# Post, página, menu e contas saíram dos dois papéis na versão 10: menu, rodapé,
# páginas e contas que não são de loja ficam com o Super Administrador, e a
# senha da loja se manda pela ficha dela. Estão aqui porque o portão do
# `/wp-admin` esconderia a volta de qualquer uma — a URL seguiria em 302, e a
# capacidade estaria de novo no papel, à espera de outra porta.
echo "Capacidades proibidas ao Administrador e ao Moderador"
if banco_alcancavel; then
  saida="$(cd "$RAIZ_PROJETO" && docker compose run --rm wpcli wp eval '
    $atores = array(
      "Administrador" => get_user_by( "login", "demo-admin-nosso-chao" ),
      "Moderador"     => get_user_by( "login", "demo-moderador" ),
    );
    if ( ! $atores["Administrador"] || ! $atores["Moderador"] ) { echo "::sem-dados\n"; exit; }

    $proibidas = array(
      "reconectar_acessar_wp_admin",
      "edit_posts",
      "publish_posts",
      "edit_others_posts",
      "delete_posts",
      "edit_pages",
      "publish_pages",
      "delete_pages",
      "edit_theme_options",
      "list_users",
      "create_users",
      "edit_users",
      "promote_users",
      "delete_users",
      "manage_options",
      "manage_woocommerce",
      "dokandar",
      "install_plugins",
      "activate_plugins",
      "edit_plugins",
      "delete_plugins",
      "switch_themes",
      "install_themes",
      "edit_themes",
      "delete_themes",
      "upload_themes",
      "edit_files",
      "update_core",
    );

    foreach ( $atores as $rotulo => $ator ) {
      foreach ( $proibidas as $cap ) {
        printf( "::%s %s: %s\n", user_can( $ator, $cap ) ? "FALHA" : "ok", $rotulo, $cap );
      }
    }

    // O outro lado: o que as telas de gestão exigem continua no papel. Uma
    // regressão que esvaziasse o papel passaria num teste que só nega.
    foreach ( array( "upload_files", "moderate_comments", "reconectar_gerir_campanhas", "reconectar_gerir_enquetes", "reconectar_moderar" ) as $cap ) {
      foreach ( $atores as $rotulo => $ator ) {
        printf( "::%s %s tem: %s\n", user_can( $ator, $cap ) ? "ok" : "FALHA", $rotulo, $cap );
      }
    }

    // Campanha e enquete **publicadas**: `map_meta_cap()` pede para elas
    // `edit_published_posts` e `delete_published_posts`, que caem na primitiva
    // de post quando o post type não as mapeia. Foi assim que a lixeira da
    // campanha passou a responder 403 quando os papéis perderam as de post.
    foreach ( array( "reconectar_campanha", "proposta_votacao" ) as $tipo ) {
      $no_ar = get_posts( array( "post_type" => $tipo, "post_status" => "publish", "numberposts" => 1, "fields" => "ids" ) );
      if ( ! $no_ar ) { continue; }
      foreach ( $atores as $rotulo => $ator ) {
        wp_set_current_user( $ator->ID );
        foreach ( array( "edit_post", "delete_post" ) as $meta ) {
          printf( "::%s %s tem: %s de %s publicada\n", current_user_can( $meta, $no_ar[0] ) ? "ok" : "FALHA", $rotulo, $meta, $tipo );
        }
      }
    }

    wp_set_current_user( $atores["Administrador"]->ID );
    $vendedor = get_user_by( "login", "demo-sabor-da-terra" );
    $produtos = $vendedor ? get_posts( array( "post_type" => "product", "author" => $vendedor->ID, "numberposts" => 1 ) ) : array();
    if ( $produtos ) {
      printf( "::%s %s\n", current_user_can( "edit_post", $produtos[0]->ID ) ? "FALHA" : "ok", "Administrador: edit_post de produto de loja sob sua gestão" );
    }' 2>/dev/null | grep "^::" | sed "s/^:://" | tr -d "\r")"

  if [ "$saida" = "sem-dados" ]; then
    echo "  --    carga de demonstração ausente; capacidades não verificadas"
  elif [ -z "$saida" ]; then
    total=$((total + 1))
    echo "  FALHA não foi possível consultar as capacidades dos papéis administrativos"
    falhas=$((falhas + 1))
  else
    # Heredoc, e não pipe: um `while` do outro lado de um pipe roda em subshell,
    # e os incrementos de `falhas` morreriam com ela — o script terminaria com
    # status 0 anunciando falhas que acabou de imprimir.
    # O rótulo já vem com o nome do ator e diz por si se o caso espera concessão
    # ou negação ("Moderador tem: upload_files"). Escrever "negado" na mensagem
    # mentiria nas linhas de concessão.
    while IFS=" " read -r estado rotulo; do
      total=$((total + 1))
      if [ "$estado" = "ok" ]; then
        [ "$verboso" = "sim" ] && echo "  ok    $rotulo"
      else
        echo "  FALHA $rotulo"
        falhas=$((falhas + 1))
      fi
    done <<FIM
$saida
FIM
  fi
else
  echo "  --    banco fora de alcance (sem Docker Compose, ou BASE fora de localhost); capacidades não verificadas"
fi

# A escalada de privilégio que `edit_users` abre, tentada de verdade.
#
# Em single-site, quem tem `edit_users` alcança **qualquer** conta, inclusive a
# do Super Administrador: trocar a senha dele e entrar com ela. E `promote_users`
# permite promover a si mesmo. As duas juntas transformariam o Administrador no
# topo em dois cliques — e o pedido de não dar acesso de desenvolvedor viraria
# decoração, sem que nenhuma tela parecesse quebrada.
#
# Os casos aqui são meta-capacidades (`edit_user`, `promote_user`), com alvo, e
# é por isso que este bloco não cabe no de cima. Desde a versão 10 as primitivas
# saíram do papel e a negação vem já delas; `negar_gestao_de_usuarios_superiores()`,
# em `map_meta_cap`, fica como segunda camada para o dia em que alguém as
# devolver. Os dois últimos casos são o contorno: sobre uma loja a conta também
# não se edita mais — a senha vai pela ficha da loja —, e sobre a própria conta
# o núcleo segue permitindo, ou o perfil de quem entra estaria fechado.
echo "Escalada de privilégio pelo Administrador"
if banco_alcancavel; then
  saida="$(cd "$RAIZ_PROJETO" && docker compose run --rm wpcli wp eval '
    $ator  = get_user_by( "login", "demo-admin-nosso-chao" );
    $super = get_user_by( "login", "admin" );
    $loja  = get_user_by( "login", "demo-sabor-da-terra" );
    if ( ! $ator || ! $super || ! $loja ) { echo "::sem-dados\n"; exit; }

    wp_set_current_user( $ator->ID );

    printf( "::%s nao edita o Super Administrador\n", current_user_can( "edit_user", $super->ID ) ? "FALHA" : "ok" );
    printf( "::%s nao apaga o Super Administrador\n", current_user_can( "delete_user", $super->ID ) ? "FALHA" : "ok" );
    printf( "::%s nao promove o Super Administrador\n", current_user_can( "promote_user", $super->ID ) ? "FALHA" : "ok" );
    printf( "::%s nao promove a si mesmo a administrator\n", current_user_can( "promote_user", $ator->ID, "administrator" ) ? "FALHA" : "ok" );

    // Os dois campos por onde o papel de destino chega de verdade, e não só o
    // argumento acima. `users.php` usa `new_role` na ação em massa e
    // `user-edit.php` usa `role`: são chaves diferentes, e ler só uma deixaria
    // o outro caminho sem regra nenhuma.
    foreach ( array( "role", "new_role" ) as $campo ) {
      $_REQUEST = array( $campo => "administrator" );
      printf( "::%s nao promove a administrator via campo %s\n", current_user_can( "promote_user", $ator->ID ) ? "FALHA" : "ok", $campo );

      $_REQUEST = array( $campo => "customer" );
      printf( "::%s nao promove uma loja a customer via campo %s\n", current_user_can( "promote_user", $loja->ID ) ? "FALHA" : "ok", $campo );
    }
    $_REQUEST = array();

    // `wp_update_user()` fica de fora de propósito, e a ausência merece nota: ela
    // é API de baixo nível e **não** consulta `map_meta_cap`, então uma tentativa
    // por ali promoveria o usuário de verdade e reprovaria um filtro que está
    // correto — além de estragar o ambiente no meio da verificação. Quem chama
    // `promote_user` é a tela, e é a tela que o caso HTTP acima exercita.
    printf( "::%s nao edita a conta de uma loja\n", current_user_can( "edit_user", $loja->ID ) ? "FALHA" : "ok" );
    printf( "::%s edita a propria conta\n", current_user_can( "edit_user", $ator->ID ) ? "ok" : "FALHA" );' 2>/dev/null | grep "^::" | sed "s/^:://" | tr -d "\r")"

  if [ "$saida" = "sem-dados" ]; then
    echo "  --    carga de demonstração ausente; escalada não verificada"
  elif [ -z "$saida" ]; then
    total=$((total + 1))
    echo "  FALHA não foi possível tentar a escalada de privilégio"
    falhas=$((falhas + 1))
  else
    # Heredoc pela mesma razão dos blocos anteriores: um `while` depois de um
    # pipe roda em subshell e os incrementos de `falhas` morreriam com ela.
    while IFS=" " read -r estado rotulo; do
      total=$((total + 1))
      if [ "$estado" = "ok" ]; then
        [ "$verboso" = "sim" ] && echo "  ok    $rotulo"
      else
        echo "  FALHA $rotulo"
        falhas=$((falhas + 1))
      fi
    done <<FIM
$saida
FIM
  fi
else
  echo "  --    banco fora de alcance (sem Docker Compose, ou BASE fora de localhost); escalada não verificada"
fi

# A trava de URL prova que o cliente não chega à listagem. Este bloco prova a
# camada de baixo, que é a que importa quando a URL muda: o bbPress processa o
# POST de criação em `template_redirect` com prioridade 8, antes da 10 em que
# `bloquear_comunidade()` está, e o handler dele só consulta a capacidade
# primitiva. Sem `negar_escrita_no_forum()`, `demo-cliente-marina` respondia SIM
# a `publish_topics` — o nonce era a única barreira.
#
# Os três casos do vendedor não são simetria decorativa: uma regressão que
# negasse a capacidade a todo mundo passaria num teste que só verifica a
# negação. E `read_forum` fecha o par pelo outro lado — a leitura do fórum
# continua livre para o cliente, que é o que o desenho pede; quem o barra em
# `/forums/` é o gate HTTP, não a capacidade.
echo "Escrita no fórum"
if banco_alcancavel; then
  saida="$(cd "$RAIZ_PROJETO" && docker compose run --rm wpcli wp eval '
    $cliente  = get_user_by( "login", "demo-cliente-marina" );
    $vendedor = get_user_by( "login", "demo-sabor-da-terra" );
    $foruns   = get_posts( array( "post_type" => "forum", "numberposts" => 1, "fields" => "ids" ) );
    $topicos  = get_posts( array( "post_type" => "topic", "numberposts" => 1, "fields" => "ids" ) );
    if ( ! $cliente || ! $vendedor || ! $foruns ) { echo "::sem-dados\n"; exit; }

    foreach ( array( "publish_topics", "publish_replies", "assign_topic_tags" ) as $cap ) {
      printf( "::%s cliente-nao-%s\n", user_can( $cliente, $cap ) ? "FALHA" : "ok", $cap );
      printf( "::%s vendedor-%s\n", user_can( $vendedor, $cap ) ? "ok" : "FALHA", $cap );
    }

    printf( "::%s cliente-le-o-forum\n", user_can( $cliente, "read_forum", $foruns[0] ) ? "ok" : "FALHA" );

    if ( $topicos && class_exists( "Reconectar_Forum" ) ) {
      $voto = Reconectar_Forum::votar( $topicos[0], 1, $cliente->ID );
      printf( "::%s cliente-nao-vota\n", is_wp_error( $voto ) ? "ok" : "FALHA" );

      $autor = (int) get_post_field( "post_author", $topicos[0] );
      $proprio = Reconectar_Forum::votar( $topicos[0], 1, $autor );
      printf( "::%s autor-nao-vota-em-si\n", is_wp_error( $proprio ) ? "ok" : "FALHA" );
    }' 2>/dev/null | grep "^::" | sed "s/^:://" | tr -d "\r")"

  if [ "$saida" = "sem-dados" ]; then
    echo "  --    carga de demonstração ausente; escrita no fórum não verificada"
  elif [ -z "$saida" ]; then
    total=$((total + 1))
    echo "  FALHA não foi possível consultar as capacidades de fórum"
    falhas=$((falhas + 1))
  else
    # Heredoc pela mesma razão do bloco anterior: um `while` depois de um pipe
    # roda em subshell e os incrementos de `falhas` morreriam com ela.
    while IFS=" " read -r estado rotulo; do
      total=$((total + 1))
      if [ "$estado" = "ok" ]; then
        [ "$verboso" = "sim" ] && echo "  ok    $rotulo"
      else
        echo "  FALHA $rotulo"
        falhas=$((falhas + 1))
      fi
    done <<FIM
$saida
FIM
  fi
else
  echo "  --    banco fora de alcance (sem Docker Compose, ou BASE fora de localhost); escrita no fórum não verificada"
fi

# A camada de baixo da resposta a serviço: quem passa em `loja_pode()`. Por
# `ReflectionMethod` porque o método é privado e porque por HTTP o nonce por
# pedido recusa antes dele (bloco "Resposta a solicitação de serviço por HTTP").
#
# O pedido é provisório e sai no `finally`: a carga de demonstração não cria
# pedido de serviço, e usar um pedido existente amarraria o teste a um id da
# máquina de desenvolvimento. Sem linha em `wp_dokan_orders` — o pedido não
# passou pelo checkout —, `dokan_get_seller_id_by_order()` deduz a loja pelos
# autores dos itens, que é o mesmo dono.
#
# `wp_set_current_user()` basta aqui, ao contrário do bloco do fórum: a trava
# lê `manage_woocommerce` e o id do usuário, nada que o bbPress aplique no
# `init`. A empresa entra entre os recusados de propósito — quem responde pelo
# serviço é a loja que o oferece, como no produto.
echo "Resposta a solicitação de serviço por WP-CLI"
if banco_alcancavel; then
  saida="$(cd "$RAIZ_PROJETO" && docker compose run --rm wpcli wp eval '
    $dono  = get_user_by( "login", "demo-atelie-raizes" );
    $outra = get_user_by( "login", "demo-sabor-da-terra" );
    $cli   = get_user_by( "login", "demo-cliente-marina" );
    $mod   = get_user_by( "login", "demo-moderador" );
    $emp   = get_user_by( "login", "demo-admin-nosso-chao" );
    $cat   = class_exists( "Reconectar_Servicos" ) ? Reconectar_Servicos::categoria_id() : 0;
    $ids   = ( $dono && $cat ) ? get_posts( array( "post_type" => "product", "author" => $dono->ID, "numberposts" => 1, "fields" => "ids", "tax_query" => array( array( "taxonomy" => "product_cat", "terms" => $cat ) ) ) ) : array();
    if ( ! $dono || ! $outra || ! $cli || ! $mod || ! $emp || ! $ids ) { echo "::sem-dados\n"; exit; }

    $pedido = wc_create_order( array( "customer_id" => $cli->ID ) );
    $pedido->add_product( wc_get_product( $ids[0] ), 1 );
    $pedido->save();
    try {
      $pode = new ReflectionMethod( "Reconectar_Servicos", "loja_pode" );
      $pode->setAccessible( true );
      $casos = array(
        array( $dono->ID, true, "loja-dona-responde" ),
        array( $outra->ID, false, "outra-loja-nao-responde" ),
        array( $cli->ID, false, "cliente-nao-responde" ),
        array( $mod->ID, false, "moderador-nao-responde" ),
        array( $emp->ID, false, "empresa-nao-responde" ),
        array( 0, false, "visitante-nao-responde" ),
      );
      foreach ( $casos as $caso ) {
        wp_set_current_user( $caso[0] );
        printf( "::%s %s\n", $caso[1] === $pode->invoke( null, $pedido ) ? "ok" : "FALHA", $caso[2] );
      }
      printf( "::%s pedido-reconhecido-como-servico\n", Reconectar_Servicos::pedido_tem_servico( $pedido ) ? "ok" : "FALHA" );
    } finally {
      $pedido->delete( true );
    }' 2>/dev/null | grep "^::" | sed "s/^:://" | tr -d "\r")"

  if [ "$saida" = "sem-dados" ]; then
    echo "  --    carga de demonstração ausente; resposta de serviço não verificada"
  elif [ -z "$saida" ]; then
    total=$((total + 1))
    echo "  FALHA não foi possível consultar a trava da resposta de serviço"
    falhas=$((falhas + 1))
  else
    # Heredoc pela mesma razão dos blocos anteriores: um `while` depois de um
    # pipe roda em subshell e os incrementos de `falhas` morreriam com ela.
    while IFS=" " read -r estado rotulo; do
      total=$((total + 1))
      if [ "$estado" = "ok" ]; then
        [ "$verboso" = "sim" ] && echo "  ok    $rotulo"
      else
        echo "  FALHA $rotulo"
        falhas=$((falhas + 1))
      fi
    done <<FIM
$saida
FIM
  fi
else
  echo "  --    banco fora de alcance (sem Docker Compose, ou BASE fora de localhost); resposta de serviço não verificada"
fi

# O bloco HTTP mede as recusas; o caminho feliz só se exercita por WP-CLI,
# porque o nonce que o CLI gera não vale no servidor. `verificar-incubadora.php`
# chama as operações direto: com o moderador, cria uma árvore de teste, salva,
# provoca conflito, publica, sobe até o teto de níveis, move e exclui — e apaga tudo
# no fim; com cliente e loja, confere que a segunda camada recusa sozinha,
# que é o que vale se a trava do handler regredir.
#
# `--user=<login>` e não `wp_set_current_user()`: o papel do bbPress só se
# aplica no `init`, e o `eval` chega depois dele.
echo "Escrita da Incubadora por WP-CLI"
if banco_alcancavel; then
  saida=""
  for usuario in demo-moderador demo-cliente-marina demo-sabor-da-terra; do
    parcial="$(cd "$RAIZ_PROJETO" && docker compose run --rm wpcli wp --user="$usuario" eval-file /var/www/scripts/verificar-incubadora.php 2>/dev/null | grep "^::" | sed "s/^:://" | tr -d "\r")"
    if [ -z "$parcial" ]; then
      parcial="FALHA $usuario-sem-resposta"
    fi
    saida="$saida$(printf '%s' "$parcial" | sed "s/^\([^ ]*\) /\1 $usuario: /")
"
  done

  while IFS=" " read -r estado rotulo; do
    [ -z "$estado" ] && continue
    total=$((total + 1))
    if [ "$estado" = "ok" ]; then
      [ "$verboso" = "sim" ] && echo "  ok    $rotulo"
    else
      echo "  FALHA $rotulo"
      falhas=$((falhas + 1))
    fi
  done <<FIM
$saida
FIM
else
  echo "  --    banco fora de alcance (sem Docker Compose, ou BASE fora de localhost); escrita da Incubadora não verificada"
fi

# Não é RBAC, e entra aqui porque este é o verificador que se roda antes de
# dar algo por pronto. `verificar-pix.php` confere o BR Code e o QR Code contra
# fontes externas — payload do BACEN, tabelas da ISO/IEC 18004 —, e não contra o
# próprio codificador: foi a leitura pela norma que achou o formato espelhado,
# que a ida e volta pelo mesmo código dava por certo. Só leitura, sem usuário.
echo "PIX e QR Code por WP-CLI"
if banco_alcancavel; then
  saida="$(cd "$RAIZ_PROJETO" && docker compose run --rm wpcli wp eval-file /var/www/scripts/verificar-pix.php 2>/dev/null | grep "^::" | sed "s/^:://" | tr -d "\r")"
  if [ -z "$saida" ]; then
    saida="FALHA verificar-pix-sem-resposta"
  fi

  while IFS=" " read -r estado rotulo; do
    [ -z "$estado" ] && continue
    total=$((total + 1))
    if [ "$estado" = "ok" ]; then
      [ "$verboso" = "sim" ] && echo "  ok    $rotulo"
    else
      echo "  FALHA $rotulo"
      falhas=$((falhas + 1))
    fi
  done <<FIM
$saida
FIM
else
  echo "  --    banco fora de alcance (sem Docker Compose, ou BASE fora de localhost); PIX não verificado"
fi

echo
if [ "$falhas" -eq 0 ]; then
  echo "$total casos, nenhuma falha."
  exit 0
fi

echo "$total casos, $falhas falha(s)." >&2
exit 1
