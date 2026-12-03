<?php
/**
 * Verificação do PIX: BR Code (`funcoes-pix.php`) e QR Code (`funcoes-qrcode.php`).
 *
 * São os dois arquivos em que um defeito sai mais caro e é mais mudo: o
 * comprador escaneia, o app do banco recusa ou não lê, e nada na plataforma
 * acusa. Até este script, nenhum dos dois tinha teste no repositório — a
 * conferência de ida e volta do QR Code foi feita à mão, fora dele.
 *
 * **Toda expectativa aqui vem de fora do código verificado.** É a lição da
 * armadilha "Ida e volta em codec autoral é cega ao erro que os dois lados
 * compartilham", no `CLAUDE.md`: comparar o codificador com um decodificador
 * que lê pelas mesmas tabelas dá "igual" a qualquer defeito comum aos dois.
 * As fontes são:
 *
 * - o payload de referência do BACEN (Manual de Padrões para Iniciação do Pix),
 *   com CRC `1D3D`;
 * - o vetor de verificação do CRC16/CCITT-FALSE (`123456789` → `29B1`);
 * - a tabela de formato do nível M e o exemplo "HELLO WORLD" 1-M do tutorial
 *   de QR Code do Thonky, que seguem a ISO/IEC 18004;
 * - as posições de formato da ISO/IEC 18004 (fig. 25), na forma da
 *   implementação de referência de Nayuki, reescritas aqui em linha/coluna;
 * - as contagens de codewords por versão da tabela 9 da norma.
 *
 * Só leitura: não grava nada no banco nem no disco.
 *
 * Cada linha sai como `::ok rótulo` ou `::FALHA rótulo`, o mesmo formato de
 * `verificar-incubadora.php`. Sai com status 1 se algum caso falhar.
 *
 * Uso:
 *   docker compose run --rm wpcli wp eval-file /var/www/scripts/verificar-pix.php
 *
 * @package reconectar-core
 */

defined( 'ABSPATH' ) || exit;

if ( ! function_exists( 'reconectar_pix_br_code' ) || ! function_exists( 'reconectar_qr_matriz' ) ) {
	echo "::FALHA funcoes-do-pix-ausentes\n";
	exit( 1 );
}

$GLOBALS['reconectar_verificar_pix_falhas'] = 0;

/**
 * Imprime o resultado de um caso e conta as falhas.
 *
 * @param bool   $condicao Resultado.
 * @param string $rotulo   Descrição, sem espaços (o leitor do shell separa no primeiro).
 * @param string $detalhe  Valor obtido, impresso só na falha, para quem for investigar.
 * @return void
 */
function reconectar_verificar_pix_caso( $condicao, $rotulo, $detalhe = '' ) {
	if ( ! $condicao ) {
		++$GLOBALS['reconectar_verificar_pix_falhas'];
	}

	printf( "::%s %s%s\n", $condicao ? 'ok' : 'FALHA', $rotulo, ( ! $condicao && '' !== $detalhe ) ? ' (' . $detalhe . ')' : '' );
}

/**
 * Lê uma cadeia TLV do EMV MPM, sem usar nada de `funcoes-pix.php`.
 *
 * O leitor é deliberadamente estrito: dois dígitos de id, dois de comprimento,
 * e o conteúdo tem de caber. É assim que o app do banco lê, e é o que pega um
 * comprimento de três dígitos que o `%02d` deixou passar.
 *
 * @param string $cadeia Cadeia TLV.
 * @return array<string,string>|null Campos por id, ou null se malformada.
 */
function reconectar_verificar_pix_tlv( $cadeia ) {
	$campos = array();
	$i      = 0;
	$n      = strlen( $cadeia );

	while ( $i < $n ) {
		if ( $i + 4 > $n || ! ctype_digit( substr( $cadeia, $i, 4 ) ) ) {
			return null;
		}

		$id          = substr( $cadeia, $i, 2 );
		$comprimento = (int) substr( $cadeia, $i + 2, 2 );

		if ( $i + 4 + $comprimento > $n ) {
			return null;
		}

		$campos[ $id ] = substr( $cadeia, $i + 4, $comprimento );
		$i            += 4 + $comprimento;
	}

	return $campos;
}

/**
 * Diz se um BR Code é bem formado: TLV válido no topo e no campo 26, CRC certo.
 *
 * @param string $codigo BR Code.
 * @return bool
 */
function reconectar_verificar_pix_bem_formado( $codigo ) {
	$campos = reconectar_verificar_pix_tlv( $codigo );

	if ( null === $campos || ! isset( $campos['26'], $campos['63'] ) ) {
		return false;
	}

	if ( null === reconectar_verificar_pix_tlv( $campos['26'] ) ) {
		return false;
	}

	return substr( $codigo, -4 ) === reconectar_pix_crc16( substr( $codigo, 0, -4 ) );
}

/**
 * Lê os quinze bits de formato de uma cópia, nas posições da ISO/IEC 18004.
 *
 * Escrito a partir da norma, e não de `reconectar_qr_posicoes_de_formato()`:
 * é essa a segunda fonte de verdade. Bit 0 é o menos significativo.
 *
 * Primeira cópia: bits 0–5 na coluna 8, linhas 0–5; bit 6 em (7,8); bit 7 em
 * (8,8); bit 8 em (8,7); bits 9–14 na linha 8, colunas 5–0 — o bit 14, o mais
 * significativo, fica em (8,0).
 *
 * Segunda cópia: bits 0–7 na linha 8, da coluna `lado-1` para a esquerda; bits
 * 8–14 na coluna 8, da linha `lado-7` para baixo.
 *
 * @param array<int,int[]> $m     Matriz.
 * @param int              $copia 1 ou 2.
 * @return int Quinze bits.
 */
function reconectar_verificar_pix_ler_formato( $m, $copia ) {
	$lado = count( $m );
	$bits = 0;

	for ( $i = 0; $i < 15; $i++ ) {
		if ( 1 === $copia ) {
			if ( $i <= 5 ) {
				$pos = array( $i, 8 );
			} elseif ( 6 === $i ) {
				$pos = array( 7, 8 );
			} elseif ( 7 === $i ) {
				$pos = array( 8, 8 );
			} elseif ( 8 === $i ) {
				$pos = array( 8, 7 );
			} else {
				$pos = array( 8, 14 - $i );
			}
		} else {
			$pos = $i < 8 ? array( 8, $lado - 1 - $i ) : array( $lado - 15 + $i, 8 );
		}

		$bits |= ( $m[ $pos[0] ][ $pos[1] ] ? 1 : 0 ) << $i;
	}

	return $bits;
}

/**
 * Máscaras da ISO/IEC 18004 (tabela 10), com i = linha e j = coluna.
 *
 * @param int $mascara Índice.
 * @param int $i       Linha.
 * @param int $j       Coluna.
 * @return bool
 */
function reconectar_verificar_pix_mascara( $mascara, $i, $j ) {
	switch ( $mascara ) {
		case 0:
			return 0 === ( $i + $j ) % 2;
		case 1:
			return 0 === $i % 2;
		case 2:
			return 0 === $j % 3;
		case 3:
			return 0 === ( $i + $j ) % 3;
		case 4:
			return 0 === ( intdiv( $i, 2 ) + intdiv( $j, 3 ) ) % 2;
		case 5:
			return 0 === ( $i * $j ) % 2 + ( $i * $j ) % 3;
		case 6:
			return 0 === ( ( $i * $j ) % 2 + ( $i * $j ) % 3 ) % 2;
		default:
			return 0 === ( ( $i + $j ) % 2 + ( $i * $j ) % 3 ) % 2;
	}
}

$rc_caso = 'reconectar_verificar_pix_caso';

/*
 * ---------------------------------------------------------------------------
 * BR Code
 * ---------------------------------------------------------------------------
 */

$rc_caso( '29B1' === reconectar_pix_crc16( '123456789' ), 'crc16-vetor-ccitt-false', reconectar_pix_crc16( '123456789' ) );

$rc_referencia = '00020126580014br.gov.bcb.pix0136123e4567-e12b-12d1-a456-4266554400005204000053039865802BR5913Fulano de Tal6008BRASILIA62070503***63041D3D';
$rc_gerado     = reconectar_pix_br_code( '123e4567-e12b-12d1-a456-426655440000', 'Fulano de Tal', 'BRASILIA' );
$rc_caso( $rc_referencia === $rc_gerado, 'br-code-igual-ao-payload-do-bacen', $rc_gerado );

$rc_com_valor = reconectar_pix_br_code( 'loja@exemplo.invalid', 'Loja', 'Maceio', 1250 );
$rc_campos    = reconectar_verificar_pix_tlv( $rc_com_valor );
$rc_caso( isset( $rc_campos['54'] ) && '1250.00' === $rc_campos['54'], 'valor-com-ponto-e-sem-milhar', (string) $rc_com_valor );
$rc_caso( reconectar_verificar_pix_bem_formado( $rc_com_valor ), 'br-code-com-valor-bem-formado' );

$rc_sem_valor = reconectar_verificar_pix_tlv( reconectar_pix_br_code( 'loja@exemplo.invalid', 'Loja', 'Maceio', 0 ) );
$rc_caso( is_array( $rc_sem_valor ) && ! isset( $rc_sem_valor['54'] ), 'valor-zero-omite-campo-54' );

$rc_acentos = reconectar_verificar_pix_tlv( reconectar_pix_br_code( 'loja@exemplo.invalid', 'João Ção', 'São Miguel dos Campos', 0, 'pedido-492!' ) );
$rc_caso( isset( $rc_acentos['59'] ) && 'Joao Cao' === $rc_acentos['59'], 'nome-sem-acento', isset( $rc_acentos['59'] ) ? $rc_acentos['59'] : '' );
// O corte em 15 cai depois do espaço ("Sao Miguel dos "): o código apara antes
// de cortar. Espaço final é válido no BR Code, então o caso só exige o prefixo.
$rc_caso( isset( $rc_acentos['60'] ) && 'Sao Miguel dos' === rtrim( $rc_acentos['60'] ) && strlen( $rc_acentos['60'] ) <= 15, 'cidade-truncada-em-15', isset( $rc_acentos['60'] ) ? $rc_acentos['60'] : '' );
$rc_caso( isset( $rc_acentos['62'] ) && '0509pedido492' === $rc_acentos['62'], 'txid-so-alfanumerico', isset( $rc_acentos['62'] ) ? $rc_acentos['62'] : '' );

$rc_caso( '' === reconectar_pix_br_code( '', 'Loja', 'Maceio' ), 'sem-chave-nao-gera' );
$rc_caso( '' === reconectar_pix_br_code( 'x@y.invalid', 'ãã', 'Maceio' ) || reconectar_verificar_pix_bem_formado( reconectar_pix_br_code( 'x@y.invalid', 'ãã', 'Maceio' ) ), 'nome-so-acento-gera-valido-ou-nada' );
$rc_caso( '' === reconectar_pix_br_code( 'x@y.invalid', 'Loja', '   ' ), 'cidade-em-branco-nao-gera' );

/*
 * O campo 26 leva GUI (18 bytes) mais a chave com cabeçalho (4 bytes). Com
 * chave acima de 77 bytes ele passa de 99, o `%02d` imprime três dígitos e o
 * TLV inteiro desalinha. O padrão do BACEN limita a chave a 77 caracteres, e
 * a montagem passou a conferir isso. O esperado é recusar —
 * string vazia, como nos demais casos de dado impossível —, não emitir código
 * que nenhum banco lê.
 */
$rc_chave_longa = str_repeat( 'a', 70 ) . '@exemplo.invalid';
$rc_longo       = reconectar_pix_br_code( $rc_chave_longa, 'Loja', 'Maceio' );
$rc_caso( '' === $rc_longo || reconectar_verificar_pix_bem_formado( $rc_longo ), 'chave-acima-de-77-bytes-nao-gera-tlv-quebrado', substr( $rc_longo, 0, 30 ) . '…' );

$rc_chave_limite = str_repeat( 'a', 61 ) . '@exemplo.invalid';
$rc_caso( 77 === strlen( $rc_chave_limite ) && reconectar_verificar_pix_bem_formado( reconectar_pix_br_code( $rc_chave_limite, 'Loja', 'Maceio' ) ), 'chave-de-77-bytes-bem-formada' );

/*
 * ---------------------------------------------------------------------------
 * Normalização da chave
 * ---------------------------------------------------------------------------
 */

if ( class_exists( 'Reconectar_Pagamento_Pix' ) ) {
	$rc_chaves = array(
		array( 'cpf', ' 123.456.789-09 ', '12345678909' ),
		array( 'cnpj', '12.345.678/0001-90', '12345678000190' ),
		array( 'telefone', '(82) 99999-8888', '+5582999998888' ),
		array( 'telefone', '(82) 3333-4444', '+558233334444' ),
		array( 'telefone', '+55 82 99999-8888', '+5582999998888' ),
		array( 'telefone', '', '' ),
		array( 'email', 'Loja@Exemplo.INVALID', 'loja@exemplo.invalid' ),
		array( 'aleatoria', '123e4567-e12b-12d1-a456-426655440000', '123e4567-e12b-12d1-a456-426655440000' ),
	);

	foreach ( $rc_chaves as $rc_indice => $rc_linha ) {
		$rc_obtida = Reconectar_Pagamento_Pix::normalizar_chave( $rc_linha[0], $rc_linha[1] );
		$rc_caso( $rc_linha[2] === $rc_obtida, 'normalizar-chave-' . $rc_linha[0] . '-' . $rc_indice, $rc_obtida );
	}
} else {
	$rc_caso( false, 'classe-pagamento-pix-ausente' );
}

/*
 * ---------------------------------------------------------------------------
 * QR Code: peças de aritmética, contra valores publicados
 * ---------------------------------------------------------------------------
 */

// Tabela de formato do nível M, máscaras 0 a 7 (Thonky, "Format and Version
// String Tables"). Escrita como texto para não depender de conta nenhuma.
$rc_formatos_m = array(
	'101010000010010',
	'101000100100101',
	'101111001111100',
	'101101101001011',
	'100010111111001',
	'100000011001110',
	'100111110010111',
	'100101010100000',
);

foreach ( $rc_formatos_m as $rc_mascara => $rc_esperado ) {
	$rc_obtido = str_pad( decbin( reconectar_qr_bits_de_formato( $rc_mascara ) ), 15, '0', STR_PAD_LEFT );
	$rc_caso( $rc_esperado === $rc_obtido, 'bits-de-formato-m' . $rc_mascara, $rc_obtido );
}

// Informação de versão (tabela D.1 da norma).
$rc_versoes = array(
	7  => '000111110010010100',
	8  => '001000010110111100',
	9  => '001001101010011001',
	10 => '001010010011010011',
	14 => '001110011000001101',
	15 => '001111100100101000',
);

foreach ( $rc_versoes as $rc_versao => $rc_esperado ) {
	$rc_obtido = str_pad( decbin( reconectar_qr_bits_de_versao( $rc_versao ) ), 18, '0', STR_PAD_LEFT );
	$rc_caso( $rc_esperado === $rc_obtido, 'bits-de-versao-v' . $rc_versao, $rc_obtido );
}

// Gerador de grau 10 em notação de expoente (Thonky, "Generator Polynomial
// Tool"). O antilog vem de um laço próprio, não de `reconectar_qr_tabelas_do_corpo()`.
$rc_antilog = array();
$rc_x       = 1;

for ( $rc_i = 0; $rc_i < 255; $rc_i++ ) {
	$rc_antilog[ $rc_i ] = $rc_x;
	$rc_x                = $rc_x << 1;

	if ( $rc_x > 255 ) {
		$rc_x ^= 285;
	}
}

$rc_gerador_10 = array_map(
	static function ( $expoente ) use ( $rc_antilog ) {
		return $rc_antilog[ $expoente ];
	},
	array( 0, 251, 67, 46, 61, 118, 70, 64, 94, 32, 45 )
);
$rc_caso( reconectar_qr_polinomio_gerador( 10 ) === $rc_gerador_10, 'polinomio-gerador-grau-10' );
$rc_caso( 1 === reconectar_qr_polinomio_gerador( 22 )[0] && 23 === count( reconectar_qr_polinomio_gerador( 22 ) ), 'polinomio-gerador-monico' );

// Correção do exemplo "HELLO WORLD" 1-M (Thonky, "Error Correction Coding").
$rc_hello_dados = array( 32, 91, 11, 120, 209, 114, 220, 77, 67, 64, 236, 17, 236, 17, 236, 17 );
$rc_hello_ec    = array( 196, 35, 39, 119, 235, 215, 231, 226, 93, 23 );
$rc_caso( reconectar_qr_correcao( $rc_hello_dados, 10 ) === $rc_hello_ec, 'reed-solomon-hello-world-1m', implode( ',', reconectar_qr_correcao( $rc_hello_dados, 10 ) ) );

// Total de codewords por versão (tabela 9 da norma) e bits de resto.
$rc_totais = array( 1 => 26, 44, 70, 100, 134, 172, 196, 242, 292, 346, 404, 466, 532, 581, 655 );
$rc_restos = array( 1 => 0, 7, 7, 7, 7, 7, 0, 0, 0, 0, 0, 0, 0, 3, 3 );

foreach ( reconectar_qr_especificacoes() as $rc_versao => $rc_espec ) {
	list( $rc_ec, $rc_b1, $rc_d1, $rc_b2, $rc_d2 ) = $rc_espec;

	$rc_total = ( $rc_b1 + $rc_b2 ) * $rc_ec + $rc_b1 * $rc_d1 + $rc_b2 * $rc_d2;
	$rc_caso( $rc_totais[ $rc_versao ] === $rc_total, 'tabela-de-blocos-v' . $rc_versao, (string) $rc_total );

	list( , $rc_reservas ) = reconectar_qr_padroes_fixos( $rc_versao );

	$rc_livres = 0;

	foreach ( $rc_reservas as $rc_linha ) {
		foreach ( $rc_linha as $rc_reservado ) {
			$rc_livres += $rc_reservado ? 0 : 1;
		}
	}

	$rc_caso( $rc_totais[ $rc_versao ] * 8 + $rc_restos[ $rc_versao ] === $rc_livres, 'modulos-livres-v' . $rc_versao, (string) $rc_livres );
}

// Capacidade em bytes no nível M (tabela 7 da norma): o maior que cabe e o
// primeiro que já não cabe.
$rc_capacidades = array( 1 => 14, 2 => 26, 7 => 122, 8 => 152, 9 => 180, 10 => 213, 15 => 412 );

foreach ( $rc_capacidades as $rc_versao => $rc_bytes ) {
	$rc_caso( $rc_versao === reconectar_qr_escolher_versao( $rc_bytes ), 'capacidade-v' . $rc_versao . '-cabe-' . $rc_bytes );
	$rc_caso( $rc_versao < reconectar_qr_escolher_versao( $rc_bytes + 1 ) || ( 15 === $rc_versao && 0 === reconectar_qr_escolher_versao( $rc_bytes + 1 ) ), 'capacidade-v' . $rc_versao . '-transborda-' . ( $rc_bytes + 1 ) );
}

/*
 * ---------------------------------------------------------------------------
 * QR Code: a matriz montada, lida pelas posições da norma
 * ---------------------------------------------------------------------------
 */

$rc_textos = array(
	'curto'    => 'PIX',
	'bacen-v7' => $rc_referencia,
	'loja-v8'  => reconectar_pix_br_code( '123e4567-e12b-12d1-a456-426655440000', 'Associacao dos Artesaos', 'Sao Miguel dos', 1234.56, 'PEDIDO492' ),
	'v10'      => str_repeat( 'reconectar ', 19 ),
);

foreach ( $rc_textos as $rc_nome => $rc_texto ) {
	$rc_m      = reconectar_qr_matriz( $rc_texto );
	$rc_versao = reconectar_qr_escolher_versao( strlen( $rc_texto ) );
	$rc_lado   = count( $rc_m );

	$rc_caso( $rc_lado === $rc_versao * 4 + 17, 'matriz-' . $rc_nome . '-lado', $rc_lado . ' em v' . $rc_versao );

	if ( ! $rc_lado ) {
		continue;
	}

	// Localizadores: canto 7×7 com borda escura, anel claro e miolo 3×3 escuro.
	$rc_localizadores_ok = true;

	foreach ( array( array( 0, 0 ), array( 0, $rc_lado - 7 ), array( $rc_lado - 7, 0 ) ) as $rc_canto ) {
		for ( $rc_a = 0; $rc_a < 7; $rc_a++ ) {
			for ( $rc_b = 0; $rc_b < 7; $rc_b++ ) {
				$rc_anel     = max( abs( $rc_a - 3 ), abs( $rc_b - 3 ) );
				$rc_esperado = 2 === $rc_anel ? 0 : 1;

				if ( $rc_esperado !== (int) $rc_m[ $rc_canto[0] + $rc_a ][ $rc_canto[1] + $rc_b ] ) {
					$rc_localizadores_ok = false;
				}
			}
		}
	}

	$rc_caso( $rc_localizadores_ok, 'matriz-' . $rc_nome . '-localizadores' );

	$rc_tempo_ok = true;

	for ( $rc_k = 8; $rc_k < $rc_lado - 8; $rc_k++ ) {
		$rc_esperado = 0 === $rc_k % 2 ? 1 : 0;

		if ( $rc_esperado !== (int) $rc_m[6][ $rc_k ] || $rc_esperado !== (int) $rc_m[ $rc_k ][6] ) {
			$rc_tempo_ok = false;
		}
	}

	$rc_caso( $rc_tempo_ok, 'matriz-' . $rc_nome . '-linhas-de-tempo' );
	$rc_caso( 1 === (int) $rc_m[ $rc_lado - 8 ][8], 'matriz-' . $rc_nome . '-modulo-escuro' );

	/*
	 * O caso que mais importa. Lido pelas posições da norma, o formato tem de
	 * ser um dos oito do nível M — e as duas cópias têm de concordar. Um leitor
	 * que encontre aqui outra palavra corrige para o formato válido mais
	 * próximo, que pode ter outro nível e outra máscara, e desmascara os dados
	 * errado: o código não é lido, ou é lido como lixo.
	 */
	$rc_formato_1 = str_pad( decbin( reconectar_verificar_pix_ler_formato( $rc_m, 1 ) ), 15, '0', STR_PAD_LEFT );
	$rc_formato_2 = str_pad( decbin( reconectar_verificar_pix_ler_formato( $rc_m, 2 ) ), 15, '0', STR_PAD_LEFT );
	$rc_mascara   = array_search( $rc_formato_1, $rc_formatos_m, true );

	$rc_caso( false !== $rc_mascara, 'matriz-' . $rc_nome . '-formato-nivel-m-pela-norma', $rc_formato_1 );
	$rc_caso( $rc_formato_1 === $rc_formato_2, 'matriz-' . $rc_nome . '-formato-copias-iguais', $rc_formato_2 );

	if ( $rc_versao >= 7 ) {
		$rc_bits_versao = 0;

		// Bloco inferior esquerdo: bit i em (lado-11 + i%3, i/3).
		for ( $rc_i = 0; $rc_i < 18; $rc_i++ ) {
			$rc_bits_versao |= (int) $rc_m[ $rc_lado - 11 + $rc_i % 3 ][ intdiv( $rc_i, 3 ) ] << $rc_i;
		}

		$rc_caso( $rc_versoes[ $rc_versao ] === str_pad( decbin( $rc_bits_versao ), 18, '0', STR_PAD_LEFT ), 'matriz-' . $rc_nome . '-versao-pela-norma' );
	}

	// A máscara declarada no formato é a que de fato foi aplicada aos dados.
	if ( false !== $rc_mascara ) {
		list( $rc_base, $rc_reservas ) = reconectar_qr_padroes_fixos( $rc_versao );
		reconectar_qr_distribuir( $rc_base, $rc_reservas, reconectar_qr_intercalar( reconectar_qr_codewords_de_dados( $rc_texto, $rc_versao ), $rc_versao ) );

		$rc_mascara_ok = true;

		for ( $rc_a = 0; $rc_a < $rc_lado; $rc_a++ ) {
			for ( $rc_b = 0; $rc_b < $rc_lado; $rc_b++ ) {
				if ( $rc_reservas[ $rc_a ][ $rc_b ] ) {
					continue;
				}

				$rc_esperado = $rc_base[ $rc_a ][ $rc_b ] ^ ( reconectar_verificar_pix_mascara( $rc_mascara, $rc_a, $rc_b ) ? 1 : 0 );

				if ( $rc_esperado !== (int) $rc_m[ $rc_a ][ $rc_b ] ) {
					$rc_mascara_ok = false;
				}
			}
		}

		$rc_caso( $rc_mascara_ok, 'matriz-' . $rc_nome . '-mascara-declarada-e-aplicada' );
	}
}

$rc_caso( array() === reconectar_qr_matriz( '' ), 'matriz-texto-vazio' );
$rc_caso( array() === reconectar_qr_matriz( str_repeat( 'x', 413 ) ), 'matriz-acima-da-v15' );

$rc_svg = reconectar_qr_svg( $rc_referencia, 'QR Code do PIX' );
$rc_caso( false !== strpos( $rc_svg, '<svg' ) && false !== strpos( $rc_svg, 'QR Code do PIX' ), 'svg-com-rotulo-acessivel' );

if ( $GLOBALS['reconectar_verificar_pix_falhas'] > 0 ) {
	printf( "%d caso(s) falharam.\n", $GLOBALS['reconectar_verificar_pix_falhas'] );
	exit( 1 );
}

echo "Todos os casos passaram.\n";
