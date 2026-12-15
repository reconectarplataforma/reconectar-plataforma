<?php
/**
 * Rótulos dos campos na lista e no cadastro de produtos do painel da loja.
 *
 * O trabalho é do `assets/js/rotulos-de-produtos.js`, cujo cabeçalho lista os
 * defeitos da auditoria WCAG de dezembro de 2026 e explica por que é script e
 * não override de template. Esta classe só decide em que telas carregá-lo e
 * entrega os textos traduzíveis.
 *
 * @package reconectar-core
 */

defined( 'ABSPATH' ) || exit;

/**
 * Rótulos dos campos de produto.
 */
class Reconectar_Rotulos_De_Produtos {

	/**
	 * Registra os ganchos.
	 *
	 * @return void
	 */
	public static function init() {
		add_action( 'wp_enqueue_scripts', array( __CLASS__, 'enfileirar' ), 100 );
	}

	/**
	 * Se a tela é a lista de produtos ou o cadastro de um produto novo.
	 *
	 * A edição pelo editor React (`/dashboard/new/#products/<id>/edit`) fica
	 * de fora: ali o DOM é do React, e o tratamento dele é outro.
	 *
	 * @return bool
	 */
	private static function eh_tela_de_produtos() {
		global $wp;

		if ( ! function_exists( 'dokan_is_seller_dashboard' ) || ! dokan_is_seller_dashboard() ) {
			return false;
		}

		$partes = array_values( array_filter( explode( '/', (string) $wp->request ) ) );

		return isset( $partes[1] ) && in_array( $partes[1], array( 'products', 'new-product' ), true );
	}

	/**
	 * Enfileira o script com os textos.
	 *
	 * @return void
	 */
	public static function enfileirar() {
		if ( ! self::eh_tela_de_produtos() ) {
			return;
		}

		wp_enqueue_script(
			'reconectar-rotulos-de-produtos',
			RECONECTAR_CORE_URL . 'assets/js/rotulos-de-produtos.js',
			array(),
			'0.1.0',
			array(
				'strategy'  => 'defer',
				'in_footer' => true,
			)
		);

		wp_localize_script(
			'reconectar-rotulos-de-produtos',
			'reconectarRotulosDeProdutos',
			array(
				'selecionarTodos' => __( 'Selecionar todos os produtos', 'reconectar-core' ),
				/* translators: %s: nome do produto. */
				'selecionarUm'    => __( 'Selecionar %s', 'reconectar-core' ),
				'filtroData'      => __( 'Filtrar por mês', 'reconectar-core' ),
				'filtroTipo'      => __( 'Filtrar por tipo', 'reconectar-core' ),
				'filtroCategoria' => __( 'Filtrar por categoria', 'reconectar-core' ),
				'filtroMarca'     => __( 'Filtrar por marca', 'reconectar-core' ),
				'busca'           => __( 'Pesquisar produtos', 'reconectar-core' ),
				'nome'            => __( 'Nome do produto', 'reconectar-core' ),
				'descricaoBreve'  => __( 'Descrição breve', 'reconectar-core' ),
			)
		);
	}
}
