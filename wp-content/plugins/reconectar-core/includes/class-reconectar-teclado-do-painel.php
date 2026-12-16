<?php
/**
 * Teclado no painel da loja: dicas que fecham com Esc e o seletor de categoria.
 *
 * O trabalho é do `assets/js/teclado-do-painel.js`, cujo cabeçalho descreve os
 * dois defeitos da auditoria WCAG de dezembro de 2026 (1.4.13 e 2.1.1). Esta
 * classe só decide onde carregá-lo e entrega os textos traduzíveis.
 *
 * @package reconectar-core
 */

defined( 'ABSPATH' ) || exit;

/**
 * Camada de teclado do painel da loja.
 */
class Reconectar_Teclado_Do_Painel {

	/**
	 * Registra os ganchos.
	 *
	 * @return void
	 */
	public static function init() {
		add_action( 'wp_enqueue_scripts', array( __CLASS__, 'enfileirar' ), 100 );
	}

	/**
	 * Enfileira o script em todo o painel da loja.
	 *
	 * Em todo, e não só no cadastro de produto: as dicas do cabeçalho
	 * ("Visitar loja", "Sair") estão em todas as abas.
	 *
	 * @return void
	 */
	public static function enfileirar() {
		if ( ! function_exists( 'dokan_is_seller_dashboard' ) || ! dokan_is_seller_dashboard() ) {
			return;
		}

		wp_enqueue_script(
			'reconectar-teclado-do-painel',
			RECONECTAR_CORE_URL . 'assets/js/teclado-do-painel.js',
			array( 'jquery' ),
			'0.1.0',
			array(
				'strategy'  => 'defer',
				'in_footer' => true,
			)
		);

		wp_localize_script(
			'reconectar-teclado-do-painel',
			'reconectarTecladoDoPainel',
			array(
				/* translators: %s: categoria escolhida. */
				'categoria'        => __( 'Categoria: %s. Alterar', 'reconectar-core' ),
				'fechar'           => __( 'Fechar', 'reconectar-core' ),
				'removerCategoria' => __( 'Remover esta categoria', 'reconectar-core' ),
				'temSubcategorias' => __( 'tem subcategorias', 'reconectar-core' ),
			)
		);
	}
}
