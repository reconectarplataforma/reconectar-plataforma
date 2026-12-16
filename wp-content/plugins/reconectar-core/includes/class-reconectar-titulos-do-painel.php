<?php
/**
 * Título do documento e `<h1>` de cada aba do painel da loja.
 *
 * A auditoria WCAG de dezembro de 2026 (2.4.2 e 2.4.6) encontrou todas as abas
 * do painel com o mesmo `<title>` — o da página do Dokan, "Dashboard" — e
 * Produtos, Pedidos e o detalhe do pedido sem nenhum `<h1>`. Quem navega por
 * leitor de tela ouvia "Dashboard" ao trocar de aba e não tinha cabeçalho para
 * saltar ao conteúdo: o único jeito de saber onde estava era percorrer a barra
 * lateral até achar o item marcado.
 *
 * O `<h1>` entra por gancho, e não por override de template, porque os dois
 * templates (`products/products-listing.php` e `orders/orders.php`) são longos
 * e mudam a cada versão do Dokan: um override teria de ser comparado a cada
 * atualização para acrescentar uma linha.
 *
 * @package reconectar-core
 */

defined( 'ABSPATH' ) || exit;

/**
 * Títulos das abas do painel da loja.
 */
class Reconectar_Titulos_Do_Painel {

	/**
	 * Registra os ganchos.
	 *
	 * @return void
	 */
	public static function init() {
		add_filter( 'document_title_parts', array( __CLASS__, 'titulo_do_documento' ), 20 );
		// Prioridade 1: o `<h1>` vem antes dos avisos que o Dokan pendura nos
		// mesmos ganchos, para o salto por cabeçalho cair no topo da tela.
		add_action( 'dokan_before_listing_product', array( __CLASS__, 'cabecalho_de_produtos' ), 1 );
		add_action( 'dokan_order_content_inside_before', array( __CLASS__, 'cabecalho_de_pedidos' ), 1 );
		// Prioridade 100: depois do Dokan (10) e da navegação da loja (20), que
		// são quem enfileira o layout React nas telas em que ele existe.
		add_action( 'wp_enqueue_scripts', array( __CLASS__, 'enfileirar_nomes_da_barra' ), 100 );
	}

	/**
	 * Carrega `barra-do-painel.js` onde a barra React do Dokan foi enfileirada.
	 *
	 * Depende do script do layout, e não de uma lista de telas: o painel da
	 * loja, o de empresas e a gestão usam a mesma barra, e quem decide onde ela
	 * aparece é o Dokan e `Reconectar_Navegacao_Da_Loja`.
	 *
	 * @return void
	 */
	public static function enfileirar_nomes_da_barra() {
		if ( ! wp_script_is( 'dokan-vendor-dashboard', 'enqueued' ) ) {
			return;
		}

		wp_enqueue_script(
			'reconectar-barra-do-painel',
			RECONECTAR_CORE_URL . 'assets/js/barra-do-painel.js',
			array( 'dokan-vendor-dashboard' ),
			'0.1.0',
			array(
				'strategy'  => 'defer',
				'in_footer' => true,
			)
		);

		wp_localize_script(
			'reconectar-barra-do-painel',
			'reconectarBarraDoPainel',
			array(
				'alternarMenu'          => __( 'Recolher ou expandir o menu lateral', 'reconectar-core' ),
				/* translators: %d: quantidade de pedidos. */
				'emProcessamentoUm'     => __( '%d pedido em processamento', 'reconectar-core' ),
				/* translators: %d: quantidade de pedidos. */
				'emProcessamentoVarios' => __( '%d pedidos em processamento', 'reconectar-core' ),
			)
		);
	}

	/**
	 * Nome da aba corrente, ou vazio fora do painel da loja.
	 *
	 * Segue a dedução do próprio Dokan em
	 * `Dashboard\Templates\Main::dashboard_side_navigation()` — o caminho depois
	 * de `/dashboard/` é a chave do menu — e procura o rótulo no mesmo
	 * `dokan_get_dashboard_nav()` que desenha a barra, para o título e o item
	 * marcado nunca dizerem coisas diferentes.
	 *
	 * @return string
	 */
	public static function aba_corrente() {
		global $wp;

		if ( ! function_exists( 'dokan_is_seller_dashboard' ) || ! dokan_is_seller_dashboard() ) {
			return '';
		}

		$pedido = self::pedido_aberto();

		if ( $pedido ) {
			/* translators: %d: número do pedido. */
			return sprintf( __( 'Pedido nº %d', 'reconectar-core' ), $pedido );
		}

		$partes = array_values( array_filter( explode( '/', (string) $wp->request ) ) );
		array_shift( $partes );

		if ( empty( $partes ) ) {
			// A Visão geral é a tela React do WooCommerce Admin, que monta o
			// próprio título; o filtro não chega a ela, e por isso não há
			// rótulo a devolver aqui.
			return '';
		}

		// Abas que têm rota no Dokan mas não têm item na barra lateral — o
		// Saque, por exemplo, foi tirado do menu e continua acessível pelo
		// endereço. Sem rótulo aqui, o título cairia no genérico da página.
		$fora_do_menu = array(
			'new-product' => __( 'Adicionar produto', 'reconectar-core' ),
			'withdraw'    => __( 'Saque', 'reconectar-core' ),
		);

		if ( isset( $fora_do_menu[ $partes[0] ] ) ) {
			return $fora_do_menu[ $partes[0] ];
		}

		if ( ! function_exists( 'dokan_get_dashboard_nav' ) ) {
			return '';
		}

		$menu = dokan_get_dashboard_nav();
		$item = isset( $menu[ $partes[0] ] ) ? $menu[ $partes[0] ] : null;

		if ( ! $item ) {
			return '';
		}

		if ( isset( $partes[1], $item['submenu'][ $partes[1] ]['title'] ) ) {
			return wp_strip_all_tags( $item['submenu'][ $partes[1] ]['title'] );
		}

		return isset( $item['title'] ) ? wp_strip_all_tags( $item['title'] ) : '';
	}

	/**
	 * Número do pedido aberto no detalhe, ou zero.
	 *
	 * Só lê o número para o rótulo: quem confere se o pedido é da loja é o
	 * template do detalhe, antes de imprimir qualquer dado dele.
	 *
	 * @return int
	 */
	private static function pedido_aberto() {
		// phpcs:ignore WordPress.Security.NonceVerification.Recommended -- só leitura, para o rótulo.
		return isset( $_GET['order_id'] ) ? absint( wp_unslash( $_GET['order_id'] ) ) : 0;
	}

	/**
	 * "<Aba> – Painel da loja – <site>".
	 *
	 * A aba vem primeiro porque é o que distingue uma aba da outra quando o
	 * leitor de tela anuncia o título ou quando há várias abas do navegador
	 * abertas no painel.
	 *
	 * @param array $partes Partes do título.
	 * @return array
	 */
	public static function titulo_do_documento( $partes ) {
		$aba = self::aba_corrente();

		if ( '' === $aba ) {
			return $partes;
		}

		$partes['title'] = $aba . ' – ' . __( 'Painel da loja', 'reconectar-core' );

		return $partes;
	}

	/**
	 * `<h1>` da lista de produtos.
	 *
	 * @return void
	 */
	public static function cabecalho_de_produtos() {
		self::imprimir_cabecalho( __( 'Produtos', 'reconectar-core' ) );
	}

	/**
	 * `<h1>` da lista de pedidos e do detalhe de um pedido.
	 *
	 * O mesmo `orders/orders.php` desenha os dois, e só o `order_id` da URL diz
	 * qual.
	 *
	 * @return void
	 */
	public static function cabecalho_de_pedidos() {
		$pedido = self::pedido_aberto();

		self::imprimir_cabecalho(
			$pedido
				/* translators: %d: número do pedido. */
				? sprintf( __( 'Pedido nº %d', 'reconectar-core' ), $pedido )
				: __( 'Pedidos', 'reconectar-core' )
		);
	}

	/**
	 * Imprime o `<h1>` com a classe que o Dokan usa nas abas que já têm um.
	 *
	 * `entry-title` é a classe dos `<h1>` de Saque e Adicionar produto: com ela,
	 * as abas novas herdam o mesmo tamanho e margem, sem CSS próprio.
	 *
	 * @param string $texto Texto do cabeçalho.
	 * @return void
	 */
	private static function imprimir_cabecalho( $texto ) {
		printf( '<h1 class="entry-title rc-painel-da-loja__titulo">%s</h1>', esc_html( $texto ) );
	}
}
