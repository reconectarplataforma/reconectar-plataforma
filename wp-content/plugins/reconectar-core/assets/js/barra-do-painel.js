/**
 * Nomes acessíveis da barra React do painel do Dokan.
 *
 * Dois defeitos da auditoria WCAG de dezembro de 2026, ambos dentro do pacote
 * compilado do Dokan (`vendor-dashboard/layout/index.js`), onde não há filtro
 * nem tradução que alcance:
 *
 * - o botão que recolhe a barra traz `aria-label="Toggle sidebar menu"` fixo
 *   no código, fora do `__()` — o leitor de tela anunciava inglês numa
 *   interface em português (3.1.2);
 * - a bolha com o número de pedidos em processamento é só um `<span>` com o
 *   número, e o link era lido "Pedidos 1": um número sem dizer de quê (2.4.4,
 *   1.3.1).
 *
 * Só se mexe em atributos que o React não controla no link (`aria-label`) ou
 * cujo valor ele não volta a escrever enquanto a prop não muda (o do botão): o
 * React compara props, não o DOM. Um nó de texto injetado dentro do link, em
 * vez do atributo, seria arrastado ou duplicado na próxima reconciliação.
 *
 * A barra monta depois do `DOMContentLoaded` e remonta ao recolher, e a bolha
 * muda de número sem recarregar a página: por isso o `MutationObserver`. A
 * guarda de "só grava se mudou" é o que impede o observador de disparar a si
 * mesmo em laço, já que gravar um atributo também é uma mutação.
 *
 * @package reconectar-core
 */
( function () {
	'use strict';

	var textos = window.reconectarBarraDoPainel || {};
	var agendado = false;

	/**
	 * Grava o atributo só quando o valor é outro.
	 *
	 * @param {Element} elemento Elemento.
	 * @param {string}  valor    Valor do `aria-label`.
	 */
	function rotular( elemento, valor ) {
		if ( valor && elemento.getAttribute( 'aria-label' ) !== valor ) {
			elemento.setAttribute( 'aria-label', valor );
		}
	}

	/**
	 * Texto do link sem o número da bolha.
	 *
	 * @param {Element} link  Link da barra.
	 * @param {Element} bolha Bolha de contagem.
	 * @return {string} Rótulo do item.
	 */
	function nomeDoItem( link, bolha ) {
		var copia = link.cloneNode( true );
		var bolhaNaCopia = copia.querySelector( '.sidebar-menu-bubble' );

		if ( bolhaNaCopia ) {
			bolhaNaCopia.remove();
		}

		return ( copia.textContent || '' ).replace( /\s+/g, ' ' ).trim() || ( bolha ? '' : link.textContent.trim() );
	}

	/**
	 * Aplica os nomes acessíveis.
	 */
	function aplicar() {
		agendado = false;

		document.querySelectorAll( 'button[aria-label="Toggle sidebar menu"]' ).forEach( function ( botao ) {
			rotular( botao, textos.alternarMenu );
		} );

		// Só o item de Pedidos tem bolha no Dokan Lite, e é a única cujo
		// significado se conhece: `Orders::add_pending_order_count()` conta
		// `wc-processing`. Uma bolha de outro item, que um complemento venha a
		// acrescentar, fica como está — dar a ela o rótulo dos pedidos seria
		// inventar o que o número conta.
		document.querySelectorAll( '.sidebar-menu-bubble' ).forEach( function ( bolha ) {
			var link = bolha.closest( 'a' );

			if ( ! link || ! /(#|\/)orders\/?$/.test( link.getAttribute( 'href' ) || '' ) ) {
				return;
			}

			var quantidade = parseInt( bolha.textContent.replace( /\D/g, '' ), 10 );
			var nome = nomeDoItem( link, bolha );

			if ( ! nome || isNaN( quantidade ) ) {
				return;
			}

			var modelo = 1 === quantidade ? textos.emProcessamentoUm : textos.emProcessamentoVarios;

			if ( modelo ) {
				rotular( link, nome + ', ' + modelo.replace( '%d', quantidade ) );
			}
		} );
	}

	/**
	 * Junta as mutações de um quadro numa aplicação só.
	 */
	function agendar() {
		if ( ! agendado ) {
			agendado = true;
			window.requestAnimationFrame( aplicar );
		}
	}

	function iniciar() {
		aplicar();
		new MutationObserver( agendar ).observe( document.body, {
			childList: true,
			subtree: true,
			characterData: true,
		} );
	}

	if ( 'loading' === document.readyState ) {
		document.addEventListener( 'DOMContentLoaded', iniciar );
	} else {
		iniciar();
	}
} )();
