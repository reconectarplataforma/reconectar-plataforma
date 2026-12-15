/**
 * Rótulos dos campos na lista de produtos e no cadastro de produto do Dokan.
 *
 * A auditoria WCAG de dezembro de 2026 (1.3.1, 3.3.2, 4.1.2) achou, nos
 * templates do Dokan Lite 5.1.3:
 *
 * - caixas de seleção da lista com `<label for="cb-select-ID">` vazio, que
 *   aponta para um `id` que o `<input>` nem tem: o leitor dizia só "caixa de
 *   seleção, não marcada", sem dizer de qual produto;
 * - filtros de data, categoria e marca sem rótulo nenhum;
 * - nome e descrição breve do produto novo só com placeholder, que some ao
 *   digitar e não é rótulo;
 * - o `<label>` de Tags com `for="product_tag"` e o `<select>` com
 *   `id="product_tag_search"`: a associação nunca existiu;
 * - "Agendar" e "Cancelar" dentro do `<label>` do preço promocional, e o nome
 *   do campo saía "Preço com desconto Agendar".
 *
 * Por script, e não por override, porque os templates são longos e mudam a
 * cada versão: um override teria de ser comparado a cada atualização do Dokan
 * para preservar meia dúzia de atributos. O painel já depende de JavaScript
 * (a barra lateral é React), então não se perde quem navega sem ele.
 *
 * Os campos com Select2 desenham um `.select2-selection` que é o que o leitor
 * de tela alcança; o `<select>` de verdade fica oculto. Por isso o rótulo vai
 * também para o `aria-labelledby` dele — mantendo o id do texto selecionado
 * que o Select2 já põe ali, para o nome continuar dizendo o valor. O Select2
 * monta depois deste script e recria o campo de busca a cada tag escolhida:
 * daí o `MutationObserver`, com a guarda de só gravar o que mudou.
 *
 * @package reconectar-core
 */
( function () {
	'use strict';

	var textos = window.reconectarRotulosDeProdutos || {};
	var agendado = false;
	var sequencia = 0;

	/**
	 * Grava um atributo só quando o valor é outro.
	 *
	 * @param {Element} elemento Elemento.
	 * @param {string}  nome     Atributo.
	 * @param {string}  valor    Valor.
	 */
	function gravar( elemento, nome, valor ) {
		if ( valor && elemento.getAttribute( nome ) !== valor ) {
			elemento.setAttribute( nome, valor );
		}
	}

	/**
	 * Id do elemento, criando um quando falta.
	 *
	 * @param {Element} elemento Elemento.
	 * @return {string} Id.
	 */
	function idDe( elemento ) {
		if ( ! elemento.id ) {
			sequencia += 1;
			elemento.id = 'rc-rotulo-' + sequencia;
		}
		return elemento.id;
	}

	/**
	 * Cria um `<label>` antes do campo, se ele ainda não tem um.
	 *
	 * @param {Element} campo    Campo.
	 * @param {string}  texto    Texto do rótulo.
	 * @param {string}  classe   Classe do rótulo.
	 * @return {Element|null} O rótulo, novo ou existente.
	 */
	function rotuloAntes( campo, texto, classe ) {
		if ( ! campo || ! texto ) {
			return null;
		}

		var existente = document.querySelector( 'label[for="' + idDe( campo ) + '"]' );

		if ( existente ) {
			if ( ! existente.textContent.trim() ) {
				existente.textContent = texto;
				existente.className = classe;
			}
			return existente;
		}

		var rotulo = document.createElement( 'label' );
		rotulo.htmlFor = campo.id;
		rotulo.className = classe;
		rotulo.textContent = texto;
		campo.parentNode.insertBefore( rotulo, campo );

		return rotulo;
	}

	/**
	 * Leva o rótulo do `<select>` ao Select2 que o substitui na tela.
	 *
	 * @param {Element} select `<select>` original.
	 * @param {Element} rotulo `<label>` dele.
	 */
	function rotularSelect2( select, rotulo ) {
		var conteiner = select.nextElementSibling;

		if ( ! rotulo || ! conteiner || ! conteiner.classList.contains( 'select2' ) ) {
			return;
		}

		var idDoRotulo = idDe( rotulo );
		var selecao = conteiner.querySelector( '.select2-selection' );

		if ( selecao ) {
			var atuais = ( selecao.getAttribute( 'aria-labelledby' ) || '' ).split( /\s+/ ).filter( function ( id ) {
				return id && id !== idDoRotulo;
			} );
			gravar( selecao, 'aria-labelledby', [ idDoRotulo ].concat( atuais ).join( ' ' ) );
		}

		// Na seleção múltipla, o foco cai no campo de busca, e é dele o nome
		// que o leitor anuncia; o placeholder era tudo o que havia.
		conteiner.querySelectorAll( '.select2-search__field' ).forEach( function ( busca ) {
			gravar( busca, 'aria-label', rotulo.textContent.trim() );
		} );
	}

	/**
	 * Lista de produtos: caixas de seleção e filtros.
	 */
	function lista() {
		var todos = document.getElementById( 'cb-select-all' );

		if ( todos ) {
			gravar( todos, 'aria-label', textos.selecionarTodos );
		}

		document.querySelectorAll( 'input.cb-select-items[data-product-name]' ).forEach( function ( caixa ) {
			if ( textos.selecionarUm ) {
				gravar( caixa, 'aria-label', textos.selecionarUm.replace( '%s', caixa.getAttribute( 'data-product-name' ) ) );
			}
		} );

		[
			[ 'filter-by-date', textos.filtroData ],
			[ 'filter-by-type', textos.filtroTipo ],
			[ 'product_cat', textos.filtroCategoria ],
			[ 'product_brand', textos.filtroMarca ],
		].forEach( function ( par ) {
			var select = document.querySelector( '.dokan-product-date-filter #' + par[ 0 ] );

			if ( select ) {
				rotularSelect2( select, rotuloAntes( select, par[ 1 ], 'screen-reader-text' ) );
			}
		} );

		var busca = document.querySelector( '.dokan-product-search-form input[name="product_search_name"]' );

		if ( busca ) {
			rotuloAntes( busca, textos.busca, 'screen-reader-text' );
		}

		var massa = document.getElementById( 'bulk-product-action-selector' );

		if ( massa ) {
			rotularSelect2( massa, document.querySelector( 'label[for="bulk-product-action-selector"]' ) );
		}
	}

	/**
	 * Cadastro de produto novo.
	 */
	function cadastro() {
		rotuloAntes( document.getElementById( 'post-title' ), textos.nome, 'form-label' );
		rotuloAntes( document.getElementById( 'post-excerpt' ), textos.descricaoBreve, 'form-label' );

		// O `<label>` de Tags existe, com o `for` errado: corrigi-lo em vez de
		// criar outro, para não aparecerem dois "Tags" na tela.
		var tags = document.getElementById( 'product_tag_search' );
		var rotuloTags = document.querySelector( 'label[for="product_tag"]' );

		if ( tags && rotuloTags && ! document.getElementById( 'product_tag' ) ) {
			rotuloTags.htmlFor = tags.id;
		}

		[ 'product_tag_search', 'product_tag_edit', 'product_brand' ].forEach( function ( id ) {
			var select = document.getElementById( id );

			if ( select && ! select.closest( '.dokan-product-date-filter' ) ) {
				rotularSelect2( select, document.querySelector( 'label[for="' + id + '"]' ) );
			}
		} );

		// Os links continuam irmãos do `<label>`, dentro do mesmo contêiner: o
		// Dokan os acha por `closest()` a partir do clique, e não pelo pai.
		document.querySelectorAll( 'label[for="_sale_price"]' ).forEach( function ( rotulo ) {
			var links = rotulo.querySelectorAll( 'a.sale_schedule, a.cancel_sale_schedule' );

			for ( var i = links.length - 1; i >= 0; i-- ) {
				rotulo.parentNode.insertBefore( links[ i ], rotulo.nextSibling );
			}
		} );
	}

	/**
	 * Aplica tudo; cada parte ignora a tela em que seus campos não existem.
	 */
	function aplicar() {
		agendado = false;
		lista();
		cadastro();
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

	/**
	 * Primeira aplicação e observador.
	 */
	function iniciar() {
		aplicar();
		new MutationObserver( agendar ).observe( document.body, {
			childList: true,
			subtree: true,
		} );
	}

	if ( 'loading' === document.readyState ) {
		document.addEventListener( 'DOMContentLoaded', iniciar );
	} else {
		iniciar();
	}
} )();
