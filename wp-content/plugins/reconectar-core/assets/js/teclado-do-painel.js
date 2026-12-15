/**
 * Teclado no painel da loja do Dokan.
 *
 * A auditoria WCAG de dezembro de 2026 achou, no Dokan Lite 5.1.3:
 *
 * - **1.4.13.** As dicas `.tips` são o tooltip do Bootstrap 3.0.0 que o Dokan
 *   embute (`vendors/tooltips/tooltips.js`), e ele não escuta tecla nenhuma: a
 *   dica aberta pelo mouse cobre o que está embaixo e só sai quando o ponteiro
 *   sai do gatilho. O critério pede que se dispense sem mover o ponteiro, e o
 *   jeito esperado é o Esc.
 * - **2.1.1.** O seletor de categoria do cadastro de produto é um `<div>` que
 *   abre um modal por clique delegado no `body`. Nada ali recebe foco: nem a
 *   caixa, nem o ×, nem as categorias, que são `<li>`. Quem usa só teclado não
 *   conseguia escolher categoria nenhuma, e o produto saía "Uncategorized".
 *   O foco também não entrava no modal ao abrir, não ficava preso nele e não
 *   voltava à caixa ao fechar.
 *
 * Por script, e não por override do template, pelo mesmo motivo do
 * `rotulos-de-produtos.js`: o modal é montado pelo `product-category-ui.js` e
 * reconstruído a cada categoria escolhida, então o markup que importa nem está
 * no template. As ações continuam sendo as do Dokan: Enter e Espaço disparam o
 * mesmo `click` que ele já escuta, e nada da lógica de escolha é duplicado.
 *
 * @package reconectar-core
 */
( function ( $ ) {
	'use strict';

	var textos = window.reconectarTecladoDoPainel || {};
	var MODAL = '#dokan-product-category-modal';
	var agendado = false;
	var abridor = null;
	var modalAberto = false;
	var ultimaCategoria = null;

	/**
	 * Grava um atributo só quando o valor é outro; sem isso o observador
	 * dispararia a si mesmo para sempre.
	 *
	 * @param {Element} elemento Elemento.
	 * @param {string}  nome     Atributo.
	 * @param {string}  valor    Valor.
	 */
	function gravar( elemento, nome, valor ) {
		if ( elemento.getAttribute( nome ) !== valor ) {
			elemento.setAttribute( nome, valor );
		}
	}

	/**
	 * Torna um elemento sem semântica operável como botão.
	 *
	 * @param {Element} elemento Elemento.
	 * @param {string}  [nome]   Nome acessível, quando o texto não basta.
	 */
	function botao( elemento, nome ) {
		gravar( elemento, 'role', 'button' );
		gravar( elemento, 'tabindex', '0' );
		gravar( elemento, 'data-rc-teclado', 'botao' );

		if ( nome ) {
			gravar( elemento, 'aria-label', nome );
		}
	}

	/**
	 * Texto de um elemento com os espaços do template colapsados.
	 *
	 * @param {Element} elemento Elemento.
	 * @return {string} Texto.
	 */
	function texto( elemento ) {
		return elemento ? elemento.textContent.replace( /\s+/g, ' ' ).trim() : '';
	}

	/**
	 * Marca a caixa, o modal e as categorias. Roda de novo a cada mutação,
	 * porque o Dokan refaz as listas inteiras a cada escolha.
	 */
	function marcar() {
		agendado = false;

		document.querySelectorAll( '.dokan-category-open-modal' ).forEach( function ( caixa ) {
			// O caminho vem em `<span>` separados por um chevron que é só
			// ícone: sem juntar à mão, o nome saía "Alimentos e Bebidas Bebidas".
			var partes = Array.prototype.map.call( caixa.querySelectorAll( '.dokan-selected-category-product' ), texto ).filter( Boolean );
			var escolhida = partes.length ? partes.join( ' › ' ) : texto( caixa.querySelector( '.dokan-select-product-category-title' ) );

			botao( caixa, ( textos.categoria || '%s' ).replace( '%s', escolhida ) );
			gravar( caixa, 'aria-haspopup', 'dialog' );
		} );

		document.querySelectorAll( '.dokan-select-product-category-remove-container' ).forEach( function ( remover ) {
			botao( remover, textos.removerCategoria );
		} );

		document.querySelectorAll( '.dokan-single-cat-add-btn' ).forEach( function ( adicionar ) {
			botao( adicionar );
		} );

		var modal = document.querySelector( MODAL );

		if ( ! modal ) {
			return;
		}

		var titulo = modal.querySelector( '.dokan-single-title' );

		if ( titulo ) {
			titulo.id = titulo.id || 'rc-categoria-titulo';
			gravar( modal, 'role', 'dialog' );
			gravar( modal, 'aria-modal', 'true' );
			gravar( modal, 'aria-labelledby', titulo.id );
		}

		// Só placeholder, que some ao digitar e não é rótulo (3.3.2).
		var busca = modal.querySelector( '#dokan-single-cat-search-input' );

		if ( busca && busca.placeholder ) {
			gravar( busca, 'aria-label', busca.placeholder );
		}

		var fechar = modal.querySelector( '#dokan-category-close-modal' );

		if ( fechar ) {
			botao( fechar, textos.fechar );
		}

		modal.querySelectorAll( '.dokan-product-category-li' ).forEach( function ( item ) {
			// O chevron é só ícone: quem não vê precisa ouvir que a categoria
			// abre outra lista, e não que ela foi escolhida e acabou.
			var nome = texto( item.querySelector( '.dokan-product-category' ) );

			if ( 'true' === String( item.getAttribute( 'data-haschild' ) ) && textos.temSubcategorias ) {
				nome += ', ' + textos.temSubcategorias;
			}

			botao( item, nome );

			if ( item.classList.contains( 'dokan-product-category-li-active' ) ) {
				gravar( item, 'aria-current', 'true' );
			} else if ( item.hasAttribute( 'aria-current' ) ) {
				item.removeAttribute( 'aria-current' );
			}
		} );

		modal.querySelectorAll( '.dokan-cat-search-res-li' ).forEach( function ( item ) {
			// O "nenhum resultado" vem como `<li>` sem termo; não é ação.
			if ( item.getAttribute( 'data-termid' ) ) {
				botao( item );
			}
		} );

		// As `<ul>` rolam na horizontal e o Chrome as põe na ordem de Tab só
		// por serem rolantes: um ponto de parada mudo entre as categorias.
		modal.querySelectorAll( '.dokan-product-category-ul' ).forEach( function ( lista ) {
			gravar( lista, 'tabindex', '-1' );
		} );

		acompanharModal( modal );
	}

	/**
	 * Leva o foco para dentro do modal ao abrir e de volta à caixa ao fechar.
	 *
	 * O Dokan abre e fecha só trocando o `display`, sem evento: por isso a
	 * transição se descobre aqui, na passagem do observador.
	 *
	 * @param {Element} modal Modal.
	 */
	function acompanharModal( modal ) {
		var visivel = 'none' !== window.getComputedStyle( modal ).display;

		if ( visivel && ! modalAberto ) {
			modalAberto = true;
			var busca = modal.querySelector( '#dokan-single-cat-search-input' );

			if ( busca ) {
				busca.focus();
			}
		} else if ( ! visivel && modalAberto ) {
			modalAberto = false;
			ultimaCategoria = null;

			if ( abridor && document.contains( abridor ) ) {
				abridor.focus();
			}
		}

		// A lista em que estava o foco foi refeita: devolvê-lo à categoria
		// escolhida, que reaparece com o mesmo termo, em vez de deixá-lo cair
		// no `body` e obrigar a recomeçar do topo da página.
		if ( visivel && ultimaCategoria && ( document.activeElement === document.body || ! modal.contains( document.activeElement ) ) ) {
			var item = modal.querySelector( '.dokan-product-category-li[data-term-id="' + ultimaCategoria + '"]' );

			if ( item ) {
				item.focus();
			}
		}
	}

	/**
	 * Junta as mutações de um quadro numa passagem só.
	 */
	function agendar() {
		if ( ! agendado ) {
			agendado = true;
			window.requestAnimationFrame( marcar );
		}
	}

	/**
	 * Elementos focáveis visíveis do modal, na ordem do documento.
	 *
	 * @param {Element} modal Modal.
	 * @return {Element[]} Focáveis.
	 */
	function focaveis( modal ) {
		return Array.prototype.filter.call(
			modal.querySelectorAll( 'button, input, [tabindex="0"]' ),
			function ( elemento ) {
				return ! elemento.disabled && elemento.getClientRects().length > 0;
			}
		);
	}

	/**
	 * Fecha as dicas abertas do Bootstrap 3.
	 *
	 * O `hide()` dele só remove a dica do documento quando `hoverState` não é
	 * `'in'`, e com o ponteiro ainda sobre o gatilho é `'in'`: a dica perderia
	 * a classe `in` e ficaria no lugar, transparente mas ocupando a tela.
	 *
	 * @return {boolean} Se alguma estava aberta.
	 */
	function fecharDicas() {
		var fechou = false;

		$( '.tips' ).each( function () {
			var dica = $( this ).data( 'bs.tooltip' );

			if ( dica && dica.$tip && dica.$tip.hasClass( 'in' ) ) {
				dica.hoverState = 'out';
				dica.hide();
				fechou = true;
			}
		} );

		return fechou;
	}

	/**
	 * Teclas: Enter e Espaço nos botões marcados, Esc e Tab no modal.
	 *
	 * @param {KeyboardEvent} evento Evento.
	 */
	function tecla( evento ) {
		var alvo = evento.target;
		var modal = document.querySelector( MODAL );
		var noModal = modal && modalAberto && modal.contains( alvo );

		if ( 'Escape' === evento.key ) {
			// A dica primeiro: com ela aberta sobre o modal, o primeiro Esc a
			// dispensa e só o segundo fecha o modal, como num menu aninhado.
			if ( fecharDicas() ) {
				return;
			}

			if ( noModal ) {
				evento.preventDefault();
				$( '#dokan-category-close-modal' ).trigger( 'click' );
			}
			return;
		}

		if ( 'Tab' === evento.key && noModal ) {
			var lista = focaveis( modal );

			if ( lista.length ) {
				var primeiro = lista[ 0 ];
				var ultimo = lista[ lista.length - 1 ];

				if ( evento.shiftKey && alvo === primeiro ) {
					evento.preventDefault();
					ultimo.focus();
				} else if ( ! evento.shiftKey && alvo === ultimo ) {
					evento.preventDefault();
					primeiro.focus();
				}
			}
			return;
		}

		if ( ( 'Enter' === evento.key || ' ' === evento.key ) && alvo.getAttribute && 'botao' === alvo.getAttribute( 'data-rc-teclado' ) ) {
			evento.preventDefault();

			if ( alvo.classList.contains( 'dokan-category-open-modal' ) ) {
				abridor = alvo;
			}

			ultimaCategoria = alvo.classList.contains( 'dokan-product-category-li' ) ? alvo.getAttribute( 'data-term-id' ) : null;

			// O `click` nativo borbulha até o `body`, onde o Dokan delega.
			alvo.click();
		}
	}

	/**
	 * Primeira passagem, observador e ouvintes.
	 */
	function iniciar() {
		marcar();
		new MutationObserver( agendar ).observe( document.body, {
			childList: true,
			subtree: true,
			attributes: true,
			attributeFilter: [ 'style', 'class' ],
		} );

		document.addEventListener( 'keydown', tecla );

		// Quem abre pelo mouse também recebe o foco de volta ao fechar.
		document.addEventListener( 'click', function ( evento ) {
			var caixa = evento.target.closest && evento.target.closest( '.dokan-category-open-modal' );

			if ( caixa ) {
				abridor = caixa;
			}
		} );
	}

	if ( 'loading' === document.readyState ) {
		document.addEventListener( 'DOMContentLoaded', iniciar );
	} else {
		iniciar();
	}
} )( window.jQuery );
