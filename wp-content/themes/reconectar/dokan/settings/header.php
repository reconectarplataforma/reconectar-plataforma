<?php
/**
 * Cabeçalho das abas de configuração da loja — override do template do Dokan.
 *
 * Cópia de `dokan-lite/templates/settings/header.php` (Dokan Lite 5.1.3). Uma
 * mudança, e nada mais: o link "Visitar loja" sai de dentro do `<h1>`. No
 * original ele morava num `<small>` com uma seta, e o nome do cabeçalho virava
 * "Configurações → Visitar loja" — é o que o leitor de tela anunciava ao
 * saltar por cabeçalhos, e o que a auditoria WCAG de dezembro de 2026 apontou
 * em 2.4.6. O link continua ao lado, com a mesma aparência.
 *
 * Por ser cópia, uma atualização do Dokan que mude este template **não chega
 * aqui**: ao subir a versão do plugin, compare os dois arquivos e reaplique a
 * mudança sobre a versão nova.
 *
 * @package reconectar
 */

defined( 'ABSPATH' ) || exit;
?>
<header class="dokan-dashboard-header">
    <div class="dokan-store-settign-header-wrap rc-configuracoes__cabecalho">
        <h1 class="entry-title"><?php echo wp_kses_post( $heading ); ?></h1>
        <a class="rc-configuracoes__visitar" href="<?php echo esc_url( dokan_get_store_url( dokan_get_current_user_id() ) ); ?>"><?php esc_html_e( 'Visit Store', 'dokan-lite' ); ?></a>
    </div>

    <?php if ( isset( $is_store_setting ) && $is_store_setting ) : ?>
        <span class="dokan-update-setting-top">
	        <button class="dokan-update-setting-top-button dokan-btn dokan-btn-theme dokan-right"><?php esc_html_e( 'Update Settings', 'dokan-lite' ); ?></button>
	    </span>
    <?php endif ?>
</header><!-- .dokan-dashboard-header -->
