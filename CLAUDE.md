# Instruções para agentes — Plataforma Reconectar

Marketplace multi-vendedor em WordPress do projeto "Reconectar" (edital
FUNDEPES/UNOPS, "Nosso Chão Nossa História"). Cinco atores: Super Administrador
(`administrator`), Administrador (`company_admin`), Moderador de Conteúdo
(`content_moderator`), Loja (`seller`) e Usuário Comum (`customer`). Licença
GPL-2.0-or-later.

**Vocabulário.** A **empresa** é a Reconectar Incubadora Digital; cada negócio
que ela cadastra é uma **Loja**. No painel de empresas e no código autoral dele,
a entidade se chama loja (`Reconectar_Lojas`, `META_LOJA_ATIVA`,
`/painel-empresas/loja/`). "Vendedor" sobrevive onde o nome é do **Dokan** — o
papel `seller`, a capacidade `dokandar`, as metas `dokan_*` — e ali não se
traduz. `Reconectar_Permissoes::eh_vendedor()` e os dois métodos de isolamento
por vendedor ficam com o nome antigo de propósito: falam do papel, não da
entidade.

Antes de mexer em qualquer coisa, leia a seção **Armadilhas** abaixo. Ela não
é uma lista de boas práticas genéricas: cada item corresponde a um erro que já
aconteceu neste repositório, e vários custaram horas. O índice está aqui; o
relato completo, em `docs/ARMADILHAS.md`.

## Mapa

| Onde | O que é |
| --- | --- |
| `docker-compose.yml` | 5 serviços: `db`, `wordpress`, `wpcli`, `demo`, `phpmyadmin` |
| `scripts/provision.sh` | instala núcleo, idioma, tema, plugins, páginas, permalinks |
| `scripts/seed/dados-demo.php` | catálogo declarativo da demonstração (só dados) |
| `scripts/seed/demo.php` | motor da carga: cria e remove (só lógica) |
| `scripts/demo-completa.sh` | ambiente + provisionamento + carga, em um comando |
| `scripts/seed-demo.sh` | atalho para `instalar` / `remover` só a carga |
| `scripts/verificar-acessos.sh` | testa as travas de RBAC por HTTP, nos cinco perfis |
| `scripts/configurar-url-dinamica.php` | grava no `wp-config.php` o bloco que resolve a URL pelo `Host` |
| `scripts/normalizar-urls.php` | converte em caminho as URLs absolutas já gravadas no banco |
| `wp-content/themes/reconectar/` | tema autoral (child theme do Storefront) |
| `wp-content/plugins/reconectar-core/` | plugin autoral: RBAC, status, governança |
| `…/includes/class-reconectar-painel-empresas.php` | painel gerencial, rota própria fora do `/wp-admin` |
| `…/includes/painel-empresas/` | os templates das telas do painel |
| `scripts/icones-de-categoria.php` | associa os ícones SVG às categorias; chamado pelo provisionamento e pela carga |
| `wp-content/themes/reconectar/assets/icones/categorias/` | os ícones de categoria, autorais e versionados |
| `…/includes/class-reconectar-modulos.php` | a tela `/modulos/`: Loja, Administrador, Moderador e Super Administrador escolhem Mercado, Incubadora ou Praça a cada login; Loja e Super Administrador têm ainda o cartão do painel |
| `…/includes/class-reconectar-painel-gestao.php` | a rota `/gestao/<area>/` na moldura do Dokan: enquetes (`…-painel-enquetes.php`), categorias do fórum (`…-painel-foruns.php`), campanhas da home (`…-painel-campanhas.php`) e a fila de moderação de avaliações e do fórum (`…-painel-moderacao.php`), para Administrador e Moderador sem o `/wp-admin` |
| `…/includes/painel-gestao/` | os templates das telas de gestão |
| `…/includes/class-reconectar-servicos.php` | serviços no mercado: preço "A combinar", solicitação sem pagamento, resposta da loja |
| `…/includes/class-reconectar-privacidade.php` | apagador e exportador nas ferramentas de privacidade do núcleo: votos, comentários da Incubadora, rastros do fórum, login social, loja |
| `…/includes/class-reconectar-email.php` | SMTP por variável de ambiente, logo e acentos da marca nos e-mails, embrulho dos de texto puro |
| `…/includes/class-reconectar-titulos-do-painel.php` | `<title>` e `<h1>` por aba do painel da loja; nomes em português da barra React (`assets/js/barra-do-painel.js`) |
| `…/includes/class-reconectar-rotulos-de-produtos.php` | rótulos da lista e do cadastro de produtos do Dokan, por `assets/js/rotulos-de-produtos.js` |
| `…/includes/class-reconectar-teclado-do-painel.php` | Esc nas dicas do Dokan e o seletor de categoria operável pelo teclado, por `assets/js/teclado-do-painel.js` |
| `…/includes/class-reconectar-migracoes.php` | migrações de dados versionadas (meta e capacidade) |
| `…/includes/class-reconectar-incubadora*.php` | a Incubadora, wiki interna: rotas, leitura, ações, sanitizador, arquivos, editor, busca, interação (vídeo em destaque, avaliação, comentários) |
| `…/includes/incubadora/` | os templates da Incubadora |
| `…/assets/vendor/tinymce/8.9.2/` | o editor da Incubadora, vendorizado; origem e licença no `LEIAME.md` |
| `scripts/verificar-incubadora.php` | operações da Incubadora por WP-CLI, chamado pelo `verificar-acessos.sh` |
| `scripts/verificar-pix.php` | BR Code e QR Code contra o BACEN e a ISO/IEC 18004, chamado pelo `verificar-acessos.sh` |
| `wp-content/themes/reconectar/bbpress/` | overrides de template do fórum |
| `wp-content/themes/reconectar/inc/forum/` | consultas, componentes e telas do Q&A; o menu "Moderar" no próprio tópico está em `reconectar_forum_moderacao()` |
| `wp-content/themes/reconectar/buddypress/` | overrides do Nouveau: feed em três colunas, perfil com capa |
| `wp-content/themes/reconectar/inc/comunidade.php` | colunas laterais e cartão "Sobre" da Comunidade; CSS em `assets/css/comunidade.css` |
| `docs/ARMADILHAS.md` | relato completo de cada armadilha do índice abaixo |
| `docs/STACKS.md` | as camadas da plataforma e por que cada uma existe |
| `docs/PERFIS_E_PERMISSOES.md` | os cinco atores e a matriz de permissões |
| `docs/ROTEIRO_PERFIS.md` | roteiro de demonstração, com credenciais |
| `docs/DADOS_DEMONSTRACAO.md` | o que a carga cria, em detalhe |
| `docs/CADASTRO_MANUAL.md` | popular um ambiente real à mão, pelo Super Administrador |
| `docs/EXCLUSAO_DE_DADOS.md` | atender pedido de exclusão: apagador primeiro, conta depois |
| `DIARIO_DESENVOLVIMENTO.md` | histórico cronológico das entregas |

Plugins e temas de terceiros **não são versionados**. Só `wp-content/themes/reconectar/`
e `wp-content/plugins/reconectar-core/` entram no Git.

## Comandos

```bash
./scripts/demo-completa.sh
```

Sobe o ambiente, provisiona e popula. Idempotente: rodar de novo não duplica
nada. Site em http://localhost:8090, painel em `/wp-admin/`, phpMyAdmin em
http://localhost:8081.

```bash
docker compose run --rm demo
```

O mesmo, supondo os serviços já de pé.

```bash
./scripts/seed-demo.sh remover
```

Apaga só os dados de demonstração, preservando a instalação.

```bash
./scripts/verificar-acessos.sh
```

628 casos: 512 de permissão, nos cinco perfis — a maior parte por HTTP, e as
operações da Incubadora por `scripts/verificar-incubadora.php` —, e 116 do PIX e
do QR Code por `scripts/verificar-pix.php`. Os dois scripts são chamados por ele.
Sai com status 1 se algum falhar. **Rode depois de mexer em qualquer coisa de
RBAC** — as travas não têm teste automatizado além deste.

```bash
./scripts/permissoes-dev.sh
```

Dono e permissões de `wp-content/`, quando host e container brigam por um
arquivo. `--conferir` só relata.

```bash
docker compose --project-directory /caminho/absoluto/para/reconectar-plataforma run --rm --entrypoint php wpcli -l /var/www/scripts/seed/demo.php
```

Lint de PHP. Não existe atalho: PHP só existe no container.

## Armadilhas

Cada linha abaixo é um erro que já aconteceu aqui. O relato completo — sintoma
medido, causa e correção — está em `docs/ARMADILHAS.md`, no mesmo tema e com o
mesmo título. **Leia o item inteiro antes de mexer na área dele.** Armadilha
nova vai para lá e ganha linha aqui no mesmo commit.

### Ambiente, Docker e WP-CLI

- **PHP só existe no container.** `php -l` no host dá exit 127; lint pelo `wpcli` (ver Comandos).
- **`scripts/` só está montado em `wpcli` e `demo`**, não em `wordpress`: o "arquivo inexistente" não é erro de sintaxe.
- **Nunca `cd` relativo.** Caminhos absolutos e `--project-directory` no `docker compose`.
- **UID 82 × 33** entre as imagens: `wpcli`/`demo` rodam como `33:33`; escrita falhando → `./scripts/permissoes-dev.sh`, nunca `chown` à mão.
- **Blocksy instalado e inativo.** O tema ativo é `reconectar`; a migração nunca aconteceu.
- **`.env*` bloqueado.** Não leia nem escreva; variável nova vai no chat para o usuário criar. Chaves no `.env.example`.
- **A porta é 8090**, não 8080.
- **O diretório do plugin é `includes/`**; `inc/` é do tema.
- **`set_date_created()`**, não `set_created_date()` (fatal em execução).
- **`--ssl=0` só vale em `wp db *`.**
- **`wp config set` não enxerga constante com valor de expressão** e duplica a linha a cada execução: use bloco delimitado (`configurar-url-dinamica.php`).
- **`pre_option_*` faz `wp option update` responder "unchanged" sem gravar** (ex.: `timezone_string`): use `--skip-plugins`.
- **`wp option patch update` exige a chave; `patch insert` exige a opção.** Use `reconectar_gravar_chave_de_opcao()` do `provision.sh`.
- **`wp eval` com `wp_set_current_user()` lê capacidade otimista**: meça com `wp --user=<login>`. Nonce gerado no CLI não vale no navegador.
- **SMTP só chega ao serviço `wordpress`**: `wp_mail` pelo `wpcli` sai pelo `mail()` e devolve `false`.

### Deploy, URLs e páginas provisionadas

- **O deploy sincroniza só `plugins/reconectar-core/` e `themes/reconectar/`.** `rsync --delete` em `wp-content/` apagaria plugins e `uploads/`, que não têm origem. Ver `.github/workflows/implantar.yml`.
- **Opção que guarda ID de anexo (`custom_logo` etc.) não atravessa o deploy**: entra no `provision.sh` ou é refeita lá.
- **`uploads/` é público e não sincronizado.** Dado pessoal vai no arranjo de `Reconectar_Comprovante::diretorio()`.
- **Fora do `localhost`, `WP_URL` tem de apontar para o host público antes do primeiro `up`**, ou todo asset sai com `localhost`.
- **`required: true` em ação composta não barra valor vazio**: o passo de conferência de secrets em `preparar-ssh` é o que protege de `rsync` como root na raiz.
- **URL absoluta gravada no banco não acompanha o `WP_HOME` dinâmico**: grave caminho; transient com URL leva o host na chave; legado via `normalizar-urls.php`.
- **O filtro de `Host` é allowlist** (localhost, loopback, redes privadas), porque o link de senha sai com ele.
- **Páginas do Woo: busque pela opção de ID** (`woocommerce_*_page_id`), nunca pelo slug, que muda com o idioma da ativação. As do Dokan podem ser pelo slug.
- **`get_page_by_path()` devolve rascunho e lixeira**: confira `post_status`.
- **Página nova se cria no `provision.sh`, antes de menu e rodapé**; existir sem o shortcode também falha em silêncio.
- **As guardas de idempotência pulam instalações antigas**: link novo em menu/rodapé precisa de bloco de reparo aditivo (`reconectar_reparar_item_de_menu()`, `reparar-rodape.php`).

### WooCommerce e checkout

- **`wc_get_orders()` ignora `meta_key`/`meta_query` em silêncio e devolve o banco inteiro.** Só `limit`, `status`, `return`, `customer`, `parent`; filtre meta em PHP.
- **O bloco `woocommerce/checkout` não desenha gateway clássico**: carrinho e checkout ficam nos shortcodes (o `provision.sh` converte).
- **`update_order_review()` grava `chosen_payment_method` antes do `do_action`**: quem impõe o meio é `impor_meio_representativo()` em `woocommerce_checkout_posted_data`.
- **O gancho `wp` não roda em `?wc-ajax=`**: remoções precisam de `wc_ajax_<ação>` e `wp_ajax_(nopriv_)woocommerce_<ação>`.
- **`! class_exists( 'X' ) || ! X::y()` curto-circuita antes do autoload** e devolve o recuo de forma intermitente.
- **`wc_cart_totals_subtotal_html()` já é o subtotal promocional**: use `reconectar_checkout_subtotal_cheio_html()`.
- **Fragmentos do checkout aceitam qualquer seletor**: linha de total fora do `#order_review` registra o seletor no filtro no mesmo commit.
- **As funções `wc_cart_totals_*_html()` imprimem, não devolvem**; `coupon_label()` já traz "Cupom:"; `shipping_html()` imprime `<tr>`.
- **`address-i18n.js` reordena as `.form-row` no init**: o colapse dos campos usa `MutationObserver` com guarda (`assets/js/checkout.js`).
- **A soma de referência de uma diferença é a do conjunto inteiro**, não a da lista filtrada na tela.
- **`post_status` é `varchar(20)` e o `sql_mode` não é estrito**: slug de status com `wc-` cabe em 20 ou é truncado em silêncio.
- **Produto com foto só na galeria fica sem imagem nas listagens**: passe por `reconectar_imagem_do_produto_id()`, nunca `get_post_thumbnail_id()`.
- **`get_terms()` com `meta_key` em `product_cat` volta vazio**: use `meta_query` com `orderby` explícito.
- **O Emogrifier reescreve o `style` dos e-mails**: estilize por classe em `woocommerce_email_styles`; base de cor é a institucional.

### Dokan

- **`wp_dokan_orders` e `wp_dokan_vendor_balance` não se limpam com o pedido**: ver `reconectar_demo_limpar_tabelas_dokan()`.
- **Meio de pagamento desconhecido é descartado ao salvar**: o PIX entra por `dokan_store_profile_settings_args` com guarda de nonce; `dokan_withdraw['withdraw_methods']` é mapa `{"paypal":"","bank":"bank","pix":"pix","whatsapp":"whatsapp"}`.
- **Meta em sub-pedido exige prioridade ≥ 30** em `woocommerce_checkout_update_order_meta`.
- **Cupom de plataforma é recusado em carrinho multi-loja**: teste cupom com uma loja só.
- **A barra React do painel decide item ativo por prefixo de URL**, e "Visitar loja" vem de `dokan_frontend_localize_script`.
- **O assistente de configuração escuta `updated_option`** e conclui por opção separada: o `provision.sh` grava as cinco à mão, comissão zero.
- **Aba nova (ou removida) no painel exige flush de reescrita** por migração versionada.
- **`flush_rewrite_rules()` em `init` 5 apaga regras de terceiros**: agende em `wp_loaded`.
- **A lista de pedidos mora num `<form>` do Dokan**: botão por célula usa o atributo `form=` com o `<form>` impresso em `dokan_order_content_inside_after`.
- **Os hooks `inside_before`/`_after` são de `orders/orders`**: ao medir `orders/listing`, dispare-os à mão.
- **`dokan_get_vendor_orders` recebe só a página corrente**: ordenação vai em `posts_clauses`.
- **A consulta da lista se reconhece por `_dokan_vendor_id` no `where`**: ver `Reconectar_Comprovante::priorizar_conferencia()`.
- **Rótulo e cor de status vêm de `switch` fechado**: status novo entra em `rotulo_no_painel_da_loja()` no mesmo commit.
- **`get_saved_products_category()` regrava os termos** com uma categoria só: produto criado por código vai numa categoria.
- **O e-mail de pedido novo da loja não dispara `woocommerce_email_order_details`**: use `_after_order_table`; meça com `pre_wp_mail`.
- **O Tailwind da barra React apaga o `outline` de foco com `!important` (0,3,0)**: prefixe `.dokan-layout`; meça o `outline-style`, não a cor.
- **`focus()` na moldura do painel é ignorado até o React montá-la** (`.dokan-dashboard-content` em `display: none`): tente por quadro, com prazo (`focarAviso()`).
- **As páginas do Dokan guardam um modelo de página que não existe**: `wp post update` grava e sai com 1; título vai por `$wpdb` (`provision.sh`).
- **"Excluir permanentemente" apaga o produto por GET, sem lixeira**: teste nunca abre link do painel sem excluir `dokan-delete-product`.
- **O Tailwind do painel põe `appearance: none` em rádio e caixa de seleção** em toda tela com a moldura: o autoral declara `appearance: auto`.
- **O `hide()` do tooltip do Dokan (Bootstrap 3) não remove a dica com o ponteiro em cima**: grave `hoverState = 'out'` antes (`fecharDicas()`).

### PIX e QR Code

- **Ida e volta no próprio codec não prova nada**: confira contra uma segunda fonte (tabelas da norma, BACEN). `scripts/verificar-pix.php` faz isso.
- **No gerador de Reed-Solomon, o índice 0 é o coeficiente líder**: trocar os lados sai recíproco e só a correção quebra.

### RBAC e permissões

- **`admin-post.php` mora em `/wp-admin`**: endpoint novo de front-end precisa da exceção no portão ou de outra rota.
- **`edit_comment` numa avaliação vira `edit_others_products`**: a moderação confere `moderate_comments` e o tipo.
- **`promote_user` sem o papel de destino (3º argumento) devolve `true`.**
- **`form.action` é sombreado por `<input name="action">`**: em teste, use `getAttribute( 'action' )`.
- **Nonce por pedido recusa antes da trava de propriedade**: a segunda camada se mede por `ReflectionClass`.
- **Negação no `/wp-admin` sai em 403, 500, 301 ou 302** conforme a tela; não espere 403 em tudo.
- **O menu "Produtos" pode levar às avaliações**, não ao catálogo.
- **Em single-site, `edit_users` alcança o `administrator`**: as primitivas de usuário saíram do papel; `negar_gestao_de_usuarios_superiores()` é a segunda camada.
- **Post type com capacidade própria declara as onze**, incluindo `*_published_*` e `*_private_*`.
- **`negar_escrita_ao_admin_de_empresas()` usa allowlist de post types**: capacidade de escrita nova exige incluir o tipo.
- **Renomear meta ou capacidade exige migração versionada** em `Reconectar_Migracoes`, com `CAPS_LEGADAS` e `clean_user_cache()`.

### bbPress e BuddyPress

- **bbPress 2.6.18 e BuddyPress 14.5.2 estão ativos**, com camada autoral em `Reconectar_Forum` e `inc/forum/`.
- **A capa do Nouveau traz CSS inline com IDs**: o override tira os IDs do header.
- **`bp-priority-nav` põe as abas em `inline-block`**: `display: flex` por ID em `comunidade.css`.
- **O `.bp-wrap` tem clearfix que vira célula de grade**: `content: none`.
- **O bbPress processa POST em `template_redirect` 8**: a escrita se barra em `map_meta_cap` (`negar_escrita_no_forum()`).
- **A integração bbPress↔BuddyPress chama função removida na 12.0**: `substituir_urls_de_perfil()`.
- **`bbp_new_topic`/`bbp_new_reply` só disparam pelo formulário**: criação por código grava metas e reconta à mão.
- **Os papéis `bbp_*` vencem os do WordPress**: `aplicar_moderacao_no_forum()` em `set_user_role`, nunca `add_user_role`.
- **`edit_forums` vira `do_not_allow` fora do keymaster**: `restaurar_gestao_de_foruns()` em prioridade 11, lendo `allcaps`.
- **O bbPress regrava `bbp_participant` em `user_register`**: a sincronização se repete na prioridade 20.

### WordPress: núcleo, dados e Incubadora

- **Aviso PHP impresso antes de redirect cancela a ação**: `WP_DEBUG_DISPLAY=false`, log em `debug.log`.
- **Ordenar por meta com `WP_Query` falha pelas duas rotas óbvias**: `posts_clauses` com `LEFT JOIN` e `COALESCE`.
- **`reconectar_demo_remover()` lista post types explicitamente** e filtra sempre por `RECONECTAR_DEMO_META`.
- **`wp_delete_term()` com a taxonomia errada devolve `false`**: busque a taxonomia no `term_taxonomy`.
- **Post type cabe em 20 caracteres e mantém `query_var`**; o `capabilities` declara só primitivas.
- **Acima de `post_max_size` o `$_POST` chega vazio**, inclusive nonce e `action`: ver `exigir_requisicao()`.
- **Rascunho novo tem `post_modified_gmt` zerado**: use `get_post_timestamp( $post, 'modified' )`.
- **`wp_get_post_revision()` recebe por referência**: passe variável, não expressão.
- **`post_status => 'any'` não alcança lixeira nem `auto-draft`.**
- **TinyMCE `inline` carrega iframes antes do servidor recusar**: filtro no cliente e esvaziar antes do `remove()`.
- **Sanitizar o conteúdo do Moderador é reconstruir por allowlist** (`Reconectar_Incubadora_Conteudo`), com `kses` em `try/finally` e nova sanitização na leitura.
- **`wp_set_comment_status()` só aceita status do núcleo**: `rc-oculto` se grava com `wp_update_comment()`.
- **Os apagadores de privacidade acham o titular pelo e-mail**: apague os dados antes da conta; dado pessoal novo entra em `Reconectar_Privacidade` no mesmo commit.
- **`NextendSocialLogin::$providers` inclui provedores fictícios**: filtre por `instanceof NextendSocialProvider`.

### CSS, tema e acessibilidade

- **`order` no CSS não muda a ordem de foco** (WCAG 2.4.3): mova o gancho, não a pintura.
- **`overflow-x: hidden` do `.site` mata `position: sticky`**: use `clip`, escopado à página.
- **`.rc-botao` existe no tema e no plugin**: telas de `/gestao/` redeclaram as variantes sob `.rc-painel-gestao`.
- **O `functions.php` do filho carrega antes do pai**: ganchos do Storefront se removem em `after_setup_theme` 20.
- **As duas `.storefront-sorting` do catálogo são simétricas**: mexa nas duas.
- **`woocommerce_show_page_title` apaga o `<h1>`**: esconda com `.rc-sem-titulo-de-pagina`.
- **O Storefront estiliza campos por seletor de atributo (0,1,1)**: repita a classe; todo `<select>` leva `font-family: inherit`.
- **CSS de plugin não herda o reset do tema**: declare `box-sizing` no componente; tokens com fallback literal.
- **`.col-1`/`.col-2` do Bootstrap colidem com o `.col2-set` do Woo**: `width: auto` escopado.
- **Vários cartões `rc-` são o próprio `<a>`**: confira o markup antes de escrever regra descendente.
- **"Ver todos" aponta para a listagem do mesmo tipo**: `reconectar_url_loja()`, `_das_lojas()`, `_das_categorias()`.
- **Clearfix do pai vira item de grade**: `content: none`, não `display: none`.
- **`max-width` do pai vence `width` autoral sem a cascata acusar**: declare os dois.
- **`<td>` em `display: flex` perde o `colspan`**: mantenha `table-cell` e use float.
- **`shop_table_responsive` não tira o `display: table`**: `table`, `tbody`, `tr` em bloco; `.remove { position: static }`.
- **Em `flex-wrap`, a quebra é decidida pela base**: `flex: 1 1 0` com `justify-content: flex-end`.
- **Esconder visualmente: absoluto zera a altura, no fluxo não sobe ao viewport**; escolha conforme o contêiner.
- **Scroll container horizontal leva `position: relative`**, ou absolutos soltos fazem o documento rolar e a barra inferior some. Diagnóstico: `scrollTo( 600, 0 ); scrollX`.

## Convenções

**Idioma.** Todo código autoral é escrito em português: nomes de função,
variáveis, comentários e documentação. A exceção é o que a API do WordPress
impõe (nomes de hook, chaves de meta com prefixo, parâmetros de terceiros).

**Comentários explicam o porquê, nunca o quê.** Um comentário que descreve o
que a linha faz é ruído; um que registra a razão de ela ser assim — a armadilha
evitada, a alternativa descartada, o defeito que já aconteceu — é o que
sobrevive à próxima leitura. Vários comentários deste repositório são o único
registro de um bug real; não os remova ao refatorar.

**PHPDoc em toda função.** Uma regressão já apagou três blocos por descuido:
revise o diff antes de commitar.

**Prefixo `reconectar_`** em funções globais, `RECONECTAR_` em constantes,
`rc-` em classes CSS do marketplace.

**Idempotência.** Todo script de carga ou provisionamento roda mais de uma vez
sem duplicar nada. Isso é requisito, não cortesia.

**Honestidade de dados.** Tempo de entrega, taxa e distância vêm de metas
gravadas. Nunca calcule um número plausível para preencher a interface: um
valor inventado que parece certo é pior que um campo vazio.

**Acessibilidade.** WCAG 2.1 é requisito do edital, junto de LGPD, GDI e GPL.
Sem `aria-pressed` em `<a>` (use `aria-current`), sem `<details open>` que
abriria menu no celular, contraste conferido.

**Sem build, sem CDN.** Bootstrap 5.3.3 auto-hospedado em `assets/bootstrap/`.
Não introduza etapa de compilação.

## Cores e tipografia

Declaradas como custom properties em `wp-content/themes/reconectar/style.css`:

| Variável | Valor |
| --- | --- |
| `--reconectar-cor-primaria` | `#31BEB1` |
| `--reconectar-cor-secundaria` | `#CF6442` |
| `--reconectar-cor-destaque` | `#F1BF3D` |
| `--reconectar-cor-institucional` | `#663191` |

Poppins na interface. Thoge **apenas** em `.site-title`.

**Nunca escreva um `font-size` literal em componente `rc-`.** A escala está no
`:root` de `assets/css/marketplace.css`, em nove degraus de razão 1,125 sobre os
16px do documento:

| Token | Valor | Papel |
| --- | --- | --- |
| `--rc-fonte-2xs` | 12px | selo, badge — **piso**, nada desce daqui |
| `--rc-fonte-xs` | 13px | rótulo auxiliar |
| `--rc-fonte-sm` | 14px | meta, apoio |
| `--rc-fonte-base` | 16px | corpo, nome de item |
| `--rc-fonte-md` | 18px | destaque |
| `--rc-fonte-lg` | 20px | subtítulo |
| `--rc-fonte-xl` | 24px | título de seção |
| `--rc-fonte-2xl` | 28px | — |
| `--rc-fonte-3xl` | 36px | título de página |

Mais `--rc-entrelinha-justa` (1.25) e `--rc-entrelinha-compacta` (1.4), para
rótulo e título: sem elas o Storefront entrega 1,618 a tudo.

A base do `html` fica em 16px de propósito: subi-la mexeria em carrinho,
checkout e painel do vendedor, que são Woo e Dokan. O painel de empresas, por
ser plugin e não poder exigir o tema, consome os degraus com fallback literal
(`var( --rc-fonte-sm, 0.875rem )`).

## Antes de dar algo por pronto

Rode o fluxo completo e leia a saída. A idempotência da carga só foi
comprovada quando a segunda execução imprimiu "já existia" em todas as linhas —
e foi a primeira execução real que revelou o bug do `wc_get_orders()`. Ler o
código não teria encontrado; rodar encontrou.
