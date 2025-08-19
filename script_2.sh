#!/bin/bash

# =============================================================================
# Script: Envio Automatizado de Arquivos para SFTP
# Descrição: Automatiza o envio diário de arquivos locais para servidor SFTP
# Autor: Sistema Automatizado
# Data: $(date +%Y-%m-%d)
# =============================================================================

set -euo pipefail  # Fail fast em caso de erro

# =============================================================================
# CONFIGURAÇÕES E VARIÁVEIS GLOBAIS
# =============================================================================

# Valores padrão dos parâmetros
readonly DEFAULT_LOCAL_DIR="//tmp"
readonly DEFAULT_FILE_EXT=".txt"
readonly DEFAULT_DATE_FILTER=$(date +%Y-%m-%d)
readonly DEFAULT_SFTP_USER="sftp_user"
readonly DEFAULT_SFTP_PASSWORD=""  # Vazio = solicitar interativamente
readonly DEFAULT_REMOTE_SFTP_DIR="/upload"
readonly DEFAULT_REMOTE_HOST="192.168.56.50"
readonly DEFAULT_REMOTE_TEMP_DIR="/tmp/xpto"

# Variável global para armazenar a senha SFTP
SFTP_PASSWORD=""

# Arquivo de log
readonly LOG_FILE="/tmp/sftp_upload_$(date +%Y%m%d).log"

# Cores para logs
readonly COLOR_RED='\033[0;31m'
readonly COLOR_GREEN='\033[0;32m'
readonly COLOR_YELLOW='\033[1;33m'
readonly COLOR_BLUE='\033[0;34m'
readonly COLOR_PURPLE='\033[0;35m'
readonly COLOR_CYAN='\033[0;36m'
readonly COLOR_WHITE='\033[1;37m'
readonly COLOR_NC='\033[0m' # No Color

# Contadores globais
TOTAL_FILES_FOUND=0
TOTAL_FILES_UPLOADED=0
TOTAL_FILES_PROCESSED=0

# =============================================================================
# FUNÇÕES DE LOG
# =============================================================================

log_message() {
    local level="$1"
    local message="$2"
    local color="$3"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    
    # Log colorido no terminal
    echo -e "${color}${timestamp} [${level}] ${message}${COLOR_NC}"
    
    # Log sem cores no arquivo
    echo "${timestamp} [${level}] ${message}" >> "$LOG_FILE"
}

log_info() {
    log_message "INFO" "$1" "$COLOR_BLUE"
}

log_success() {
    log_message "SUCCESS" "$1" "$COLOR_GREEN"
}

log_warning() {
    log_message "WARNING" "$1" "$COLOR_YELLOW"
}

log_error() {
    log_message "ERROR" "$1" "$COLOR_RED"
}

log_header() {
    local message="$1"
    local separator=$(printf '=%.0s' {1..80})
    
    echo -e "${COLOR_PURPLE}${separator}${COLOR_NC}"
    log_message "HEADER" "$message" "$COLOR_PURPLE"
    echo -e "${COLOR_PURPLE}${separator}${COLOR_NC}"
}

# =============================================================================
# FUNÇÕES DE AUTENTICAÇÃO
# =============================================================================

get_sftp_password() {
    local sftp_user="$1"
    
    # Verifica se já temos a senha (variável de ambiente ou parâmetro)
    if [[ -n "${SFTP_PASSWORD:-}" ]]; then
        log_info "Usando senha SFTP fornecida via variável/parâmetro"
        return 0
    fi
    
    # Verifica variável de ambiente
    if [[ -n "${SFTP_PASS:-}" ]]; then
        SFTP_PASSWORD="$SFTP_PASS"
        log_info "Usando senha SFTP da variável de ambiente SFTP_PASS"
        return 0
    fi
    
    # Verifica arquivo de configuração seguro
    local config_file="$HOME/.config/sftp_credentials"
    if [[ -f "$config_file" ]] && [[ -r "$config_file" ]]; then
        # Procura por linha com formato: usuario:senha
        local stored_password=$(grep "^$sftp_user:" "$config_file" 2>/dev/null | cut -d':' -f2)
        if [[ -n "$stored_password" ]]; then
            SFTP_PASSWORD="$stored_password"
            log_info "Usando senha SFTP do arquivo de configuração: $config_file"
            return 0
        fi
    fi
    
    # Solicita senha interativamente
    log_info "Senha SFTP não fornecida. Solicitando entrada interativa..."
    
    while [[ -z "$SFTP_PASSWORD" ]]; do
        echo -e "${COLOR_CYAN}Digite a senha para o usuário SFTP '$sftp_user':${COLOR_NC}" >&2
        read -s -p "Senha SFTP: " SFTP_PASSWORD
        echo >&2
        
        if [[ -z "$SFTP_PASSWORD" ]]; then
            log_warning "Senha não pode estar vazia. Tente novamente."
        fi
    done
    
    log_success "Senha SFTP obtida com sucesso"
    return 0
}

create_config_file_template() {
    local config_file="$HOME/.config/sftp_credentials"
    local config_dir="$(dirname "$config_file")"
    
    log_info "Criando template de arquivo de configuração..."
    
    # Cria diretório se não existir
    mkdir -p "$config_dir"
    
    # Cria arquivo template se não existir
    if [[ ! -f "$config_file" ]]; then
        cat > "$config_file" << EOF
# Arquivo de configuração para senhas SFTP
# Formato: usuario:senha
# Exemplo:
# sftp_user:minhasenha123
# outro_user:outrasenha456

# Adicione suas credenciais aqui:
# $DEFAULT_SFTP_USER:SUA_SENHA_AQUI
EOF
        
        # Define permissões seguras
        chmod 600 "$config_file"
        
        log_info "Template criado em: $config_file"
        log_info "Configure suas credenciais e defina permissões seguras (600)"
    fi
}

# Função para testar senha SFTP
test_sftp_password() {
    local remote_host="$1"
    local sftp_user="$2"
    local sftp_password="$3"
    
    log_info "Testando autenticação SFTP..."
    
    # Teste básico de autenticação
    local test_result
    test_result=$(ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no -i ~/.ssh/windows "devops@$remote_host" "sshpass -p '$sftp_password' sftp -o StrictHostKeyChecking=no -o PasswordAuthentication=yes $sftp_user@localhost <<< 'pwd; quit'" 2>&1)
    
    if echo "$test_result" | grep -q "^/"; then
        log_success "Autenticação SFTP válida"
        return 0
    else
        log_error "Falha na autenticação SFTP"
        log_error "Verifique se o usuário '$sftp_user' existe e a senha está correta"
        
        # Mostra detalhes do erro se disponível
        if [[ -n "$test_result" ]]; then
            log_error "Detalhes: $test_result"
        fi
        
        return 1
    fi
}

validate_directory() {
    local dir="$1"
    local dir_type="$2"
    
    if [[ ! -d "$dir" ]]; then
        log_error "Diretório $dir_type não existe: $dir"
        return 1
    fi
    
    if [[ ! -r "$dir" ]]; then
        log_error "Sem permissão de leitura no diretório $dir_type: $dir"
        return 1
    fi
    
    log_info "Diretório $dir_type validado: $dir"
    return 0
}

validate_date_format() {
    local date_str="$1"
    
    if ! date -d "$date_str" >/dev/null 2>&1; then
        log_error "Formato de data inválido: $date_str"
        return 1
    fi
    
    log_info "Data validada: $date_str"
    return 0
}

validate_remote_connection() {
    local remote_host="$1"
    
    log_info "Testando conectividade com o servidor remoto: $remote_host"
    
    if ! ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no -i ~/.ssh/windows "devops@$remote_host" "echo 'Conexão OK'" >/dev/null 2>&1; then
        log_error "Falha na conexão SSH com: $remote_host"
        log_error "Verifique se as chaves SSH estão configuradas corretamente"
        return 1
    fi
    
    log_success "Conexão SSH estabelecida com sucesso: $remote_host"
    return 0
}

# Função adicional para diagnóstico SFTP
validate_sftp_connectivity() {
    local remote_host="$1"
    local sftp_user="$2"
    
    log_info "Testando conectividade SFTP básica..."
    
    # Obtém senha SFTP se necessário
    get_sftp_password "$sftp_user" || return 1
    
    # Teste básico de conectividade SFTP
    if test_sftp_password "$remote_host" "$sftp_user" "$SFTP_PASSWORD"; then
        return 0
    else
        # Se a senha falhar, permite nova tentativa
        log_warning "Falha na autenticação. Deseja tentar uma nova senha? (s/n)"
        read -r retry_password
        
        if [[ "$retry_password" =~ ^[Ss]$ ]]; then
            SFTP_PASSWORD=""  # Reset para solicitar nova senha
            get_sftp_password "$sftp_user" || return 1
            test_sftp_password "$remote_host" "$sftp_user" "$SFTP_PASSWORD"
        else
            return 1
        fi
    fi
}

# =============================================================================
# FUNÇÃO DE BUSCA DE ARQUIVOS
# =============================================================================

find_files() {
    local local_dir="$1"
    local file_ext="$2"
    local date_filter="$3"
    
    log_info "Iniciando busca de arquivos..."
    log_info "Diretório: $local_dir"
    log_info "Extensão: $file_ext"
    log_info "Data de filtro: $date_filter"
    
    # Array para armazenar arquivos encontrados
    local -a found_files=()
    
    # Busca arquivos usando find com suporte a espaços
    while IFS= read -r -d '' file; do
        found_files+=("$file")
        log_info "Arquivo encontrado: $(basename "$file")"
    done < <(find "$local_dir" -maxdepth 1 -type f -name "*$file_ext" -newermt "$date_filter" -print0 2>/dev/null)
    
    TOTAL_FILES_FOUND=${#found_files[@]}
    
    if [[ $TOTAL_FILES_FOUND -eq 0 ]]; then
        log_warning "Nenhum arquivo encontrado com os critérios especificados"
        return 1
    fi
    
    log_success "Total de arquivos encontrados: $TOTAL_FILES_FOUND"
    
    # Exporta array para uso em outras funções
    printf '%s\0' "${found_files[@]}" > /tmp/found_files.txt
    return 0
}

# =============================================================================
# FUNÇÃO DE ENVIO SCP
# =============================================================================

upload_files_scp() {
    local remote_host="$1"
    local remote_temp_dir="$2"
    
    log_info "Iniciando envio SCP para diretório temporário..."
    
    # Cria diretório temporário remoto se não existir
    ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no -i ~/.ssh/windows "devops@$remote_host" "mkdir -p '$remote_temp_dir'" || {
        log_error "Falha ao criar diretório temporário remoto: $remote_temp_dir"
        return 1
    }
    
    # Array para arquivos enviados com sucesso
    local -a uploaded_files=()
    
    # Lê arquivos do arquivo temporário
    while IFS= read -r -d '' file; do
        local filename=$(basename "$file")
        
        log_info "Enviando via SCP: $filename"
        
        if scp -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no -i ~/.ssh/windows "$file" "devops@$remote_host:$remote_temp_dir/" >/dev/null 2>&1; then
            uploaded_files+=("$file")
            log_success "SCP concluído: $filename"
        else
            log_error "Falha no SCP: $filename"
        fi
        
    done < /tmp/found_files.txt
    
    TOTAL_FILES_UPLOADED=${#uploaded_files[@]}
    
    if [[ $TOTAL_FILES_UPLOADED -eq 0 ]]; then
        log_error "Nenhum arquivo foi enviado via SCP"
        return 1
    fi
    
    log_success "Total de arquivos enviados via SCP: $TOTAL_FILES_UPLOADED"
    
    # Salva lista de arquivos enviados
    printf '%s\0' "${uploaded_files[@]}" > /tmp/uploaded_files.txt
    return 0
}

# =============================================================================
# FUNÇÃO DE UPLOAD SFTP
# =============================================================================

upload_files_sftp() {
    local remote_host="$1"
    local sftp_user="$2"
    local remote_sftp_dir="$3"
    local remote_temp_dir="$4"
    
    log_info "Iniciando upload SFTP..."
    
    # Cria arquivo de comandos SFTP
    local sftp_commands="/tmp/sftp_commands_$.txt"
    
    # Comando para criar diretório SFTP se não existir
    echo "mkdir $remote_sftp_dir" > "$sftp_commands"
    echo "cd $remote_sftp_dir" >> "$sftp_commands"
    
    # Adiciona comandos de upload para cada arquivo
    while IFS= read -r -d '' file; do
        local filename=$(basename "$file")
        echo "put $remote_temp_dir/$filename" >> "$sftp_commands"
        log_info "Adicionado ao batch SFTP: $filename"
    done < /tmp/uploaded_files.txt
    
    echo "quit" >> "$sftp_commands"
    
    log_info "Executando comandos SFTP em modo batch..."
    log_info "Arquivo de comandos SFTP criado: $sftp_commands"
    
    # Debug: mostra comandos SFTP que serão executados
    log_info "Comandos SFTP a serem executados:"
    while IFS= read -r line; do
        log_info "  $line"
    done < "$sftp_commands"
    
    # Executa SFTP via SSH com redirecionamento do arquivo de comandos
    log_info "Executando: ssh devops@$remote_host sshpass -p 0301 sftp -b - $sftp_user@localhost"
    
    # Captura stderr para debug
    local sftp_error="/tmp/sftp_error_$.txt"
    
    if ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no -i ~/.ssh/windows "devops@$remote_host" "sshpass -p 0301 sftp -o StrictHostKeyChecking=no -b - $sftp_user@localhost" < "$sftp_commands" 2>"$sftp_error"; then
        log_success "Upload SFTP concluído com sucesso"
        rm -f "$sftp_commands" "$sftp_error"
        return 0
    else
        log_error "Falha no upload SFTP"
        
        # Mostra erro detalhado se houver
        if [[ -s "$sftp_error" ]]; then
            log_error "Detalhes do erro SFTP:"
            while IFS= read -r line; do
                log_error "  $line"
            done < "$sftp_error"
        fi
        
        # Teste de conectividade SFTP simples
        log_info "Testando conectividade SFTP básica..."
        if ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no -i ~/.ssh/windows "devops@$remote_host" "sshpass -p '$SFTP_PASSWORD' sftp -o StrictHostKeyChecking=no -o PasswordAuthentication=yes $sftp_user@localhost <<< 'pwd; quit'" 2>/dev/null; then
            log_info "Conectividade SFTP OK - problema pode estar nos comandos"
        else
            log_error "Falha na conectividade SFTP básica"
        fi
        
        rm -f "$sftp_commands" "$sftp_error"
        return 1
    fi
}

# =============================================================================
# FUNÇÃO DE VALIDAÇÃO DO UPLOAD
# =============================================================================

validate_sftp_upload() {
    local remote_host="$1"
    local sftp_user="$2"
    local remote_sftp_dir="$3"
    
    log_info "Validando upload SFTP..."
    
    local validation_success=true
    
    # Verifica cada arquivo enviado
    while IFS= read -r -d '' file; do
        local filename=$(basename "$file")
        
        log_info "Validando arquivo: $filename"
        
        # Comando para verificar se arquivo existe no SFTP
        local check_result="/tmp/sftp_check_$.txt"
        
        # Executa verificação SFTP
        if ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no -i ~/.ssh/windows "devops@$remote_host" "sshpass -p '$SFTP_PASSWORD' sftp -o StrictHostKeyChecking=no -o PasswordAuthentication=yes $sftp_user@localhost <<< 'cd $remote_sftp_dir; ls $filename; quit'" > "$check_result" 2>&1; then
            
            # Verifica se o arquivo realmente foi listado
            if grep -q "$filename" "$check_result"; then
                log_success "Validação OK: $filename"
            else
                log_error "Validação FALHOU: $filename não encontrado no diretório SFTP"
                validation_success=false
            fi
        else
            log_error "Validação FALHOU: $filename - erro na conexão SFTP"
            validation_success=false
            
            # Mostra detalhes do erro se houver
            if [[ -s "$check_result" ]]; then
                log_error "Detalhes do erro:"
                while IFS= read -r line; do
                    log_error "  $line"
                done < "$check_result"
            fi
        fi
        
        rm -f "$check_result"
        
    done < /tmp/uploaded_files.txt
    
    if $validation_success; then
        log_success "Todos os arquivos foram validados no SFTP"
        return 0
    else
        log_error "Falha na validação de alguns arquivos"
        return 1
    fi
}

# =============================================================================
# FUNÇÃO DE RENOMEAÇÃO DE ARQUIVOS
# =============================================================================

rename_processed_files() {
    log_info "Iniciando renomeação dos arquivos processados..."
    
    local renamed_count=0
    
    # Renomeia cada arquivo enviado
    while IFS= read -r -d '' file; do
        local new_name="${file}.batch_processed"
        
        if mv "$file" "$new_name" 2>/dev/null; then
            log_success "Arquivo renomeado: $(basename "$file") → $(basename "$new_name")"
            ((renamed_count++))
        else
            log_error "Falha ao renomear: $(basename "$file")"
        fi
        
    done < /tmp/uploaded_files.txt
    
    TOTAL_FILES_PROCESSED=$renamed_count
    log_success "Total de arquivos renomeados: $TOTAL_FILES_PROCESSED"
    return 0
}

# =============================================================================
# FUNÇÃO DE LIMPEZA
# =============================================================================

cleanup() {
    log_info "Executando limpeza de arquivos temporários..."
    
    # Remove arquivos temporários locais
    rm -f /tmp/found_files.txt /tmp/uploaded_files.txt
    
    # Remove arquivos temporários remotos
    if [[ -n "${REMOTE_HOST:-}" ]] && [[ -n "${REMOTE_TEMP_DIR:-}" ]]; then
        ssh -o ConnectTimeout=10 -o BatchMode=yes -o StrictHostKeyChecking=no -i ~/.ssh/windows "devops@$REMOTE_HOST" "rm -rf '$REMOTE_TEMP_DIR'/*" 2>/dev/null || true
        log_info "Arquivos temporários remotos removidos"
    fi
    
    log_info "Limpeza concluída"
}

# =============================================================================
# FUNÇÃO PRINCIPAL
# =============================================================================

main() {
    # Captura parâmetros com valores padrão
    local local_dir="${1:-$DEFAULT_LOCAL_DIR}"
    local file_ext="${2:-$DEFAULT_FILE_EXT}"
    local date_filter="${3:-$DEFAULT_DATE_FILTER}"
    local sftp_user="${4:-$DEFAULT_SFTP_USER}"
    local remote_sftp_dir="${5:-$DEFAULT_REMOTE_SFTP_DIR}"
    local remote_host="${6:-$DEFAULT_REMOTE_HOST}"
    local remote_temp_dir="${7:-$DEFAULT_REMOTE_TEMP_DIR}"
    local sftp_password="${8:-$DEFAULT_SFTP_PASSWORD}"  # Novo parâmetro para senha
    
    # Define senha global se fornecida
    if [[ -n "$sftp_password" ]]; then
        SFTP_PASSWORD="$sftp_password"
    fi
    
    # Exporta variáveis para cleanup
    export REMOTE_HOST="$remote_host"
    export REMOTE_TEMP_DIR="$remote_temp_dir"
    
    # Configura trap para limpeza em caso de saída
    trap cleanup EXIT
    
    # Header do script
    log_header "INÍCIO DO PROCESSO DE UPLOAD SFTP AUTOMATIZADO"
    
    # Exibe configurações (sem mostrar senha)
    log_info "Configurações do processo:"
    log_info "  Diretório local: $local_dir"
    log_info "  Extensão de arquivo: $file_ext"
    log_info "  Filtro de data: $date_filter"
    log_info "  Usuário SFTP: $sftp_user"
    log_info "  Diretório SFTP remoto: $remote_sftp_dir"
    log_info "  Servidor remoto: $remote_host"
    log_info "  Diretório temporário: $remote_temp_dir"
    log_info "  Senha SFTP: $([ -n "$SFTP_PASSWORD" ] && echo '[FORNECIDA]' || echo '[SERÁ SOLICITADA]')"
    log_info "  Arquivo de log: $LOG_FILE"
    
    # Validações iniciais
    log_header "EXECUTANDO VALIDAÇÕES INICIAIS"
    
    validate_directory "$local_dir" "local" || exit 1
    validate_date_format "$date_filter" || exit 1
    validate_remote_connection "$remote_host" || exit 1
    validate_sftp_connectivity "$remote_host" "$sftp_user" || exit 1
    
    # Busca de arquivos
    log_header "BUSCANDO ARQUIVOS"
    
    if ! find_files "$local_dir" "$file_ext" "$date_filter"; then
        log_warning "Processo finalizado: nenhum arquivo para processar"
        exit 0
    fi
    
    # Upload SCP
    log_header "ENVIANDO ARQUIVOS VIA SCP"
    
    if ! upload_files_scp "$remote_host" "$remote_temp_dir"; then
        log_error "Processo abortado: falha no envio SCP"
        exit 1
    fi
    
    # Upload SFTP
    log_header "EXECUTANDO UPLOAD SFTP"
    
    if ! upload_files_sftp "$remote_host" "$sftp_user" "$remote_sftp_dir" "$remote_temp_dir"; then
        log_error "Processo abortado: falha no upload SFTP"
        exit 1
    fi
    
    # Validação SFTP
    log_header "VALIDANDO UPLOAD SFTP"
    
    if ! validate_sftp_upload "$remote_host" "$sftp_user" "$remote_sftp_dir"; then
        log_error "Processo abortado: falha na validação SFTP"
        exit 1
    fi
    
    # Renomeação de arquivos
    log_header "RENOMEANDO ARQUIVOS PROCESSADOS"
    
    rename_processed_files
    
    # Relatório final
    log_header "RELATÓRIO FINAL"
    
    log_success "Processo concluído com sucesso!"
    log_info "Estatísticas finais:"
    log_info "  Arquivos encontrados: $TOTAL_FILES_FOUND"
    log_info "  Arquivos enviados via SCP: $TOTAL_FILES_UPLOADED"
    log_info "  Arquivos processados: $TOTAL_FILES_PROCESSED"
    log_info "  Log salvo em: $LOG_FILE"
    
    log_header "PROCESSO FINALIZADO COM SUCESSO"
}

# =============================================================================
# FUNÇÃO DE AJUDA
# =============================================================================

show_help() {
    cat << EOF
${COLOR_WHITE}Script de Upload SFTP Automatizado${COLOR_NC}

${COLOR_CYAN}USO:${COLOR_NC}
    $0 [diretorio_local] [extensao] [data_filtro] [usuario_sftp] [dir_sftp_remoto] [servidor_remoto] [dir_temp_remoto]

${COLOR_CYAN}PARÂMETROS:${COLOR_NC}
    diretorio_local    : Diretório local para busca de arquivos (default: $DEFAULT_LOCAL_DIR)
    extensao          : Extensão dos arquivos (default: $DEFAULT_FILE_EXT)
    data_filtro       : Data para filtro find -newermt (default: $DEFAULT_DATE_FILTER)
    usuario_sftp      : Usuário SFTP (default: $DEFAULT_SFTP_USER)
    dir_sftp_remoto   : Diretório remoto SFTP (default: $DEFAULT_REMOTE_SFTP_DIR)
    servidor_remoto   : Servidor remoto (default: $DEFAULT_REMOTE_HOST)
    dir_temp_remoto   : Diretório temporário remoto (default: $DEFAULT_REMOTE_TEMP_DIR)

${COLOR_CYAN}EXEMPLOS:${COLOR_NC}
    $0
    $0 /home/user/docs .pdf 2024-01-01
    $0 /var/data .csv yesterday ftpuser /upload/csv server.com /tmp/upload

${COLOR_CYAN}RECURSOS:${COLOR_NC}
    ✓ Logs coloridos e detalhados
    ✓ Suporte a espaços em nomes de arquivos
    ✓ Validação completa de conectividade
    ✓ Upload em lote via SFTP
    ✓ Renomeação automática de arquivos processados
    ✓ Limpeza automática de arquivos temporários

${COLOR_CYAN}PRÉ-REQUISITOS:${COLOR_NC}
    • Chaves SSH configuradas para o servidor remoto
    • Acesso SFTP configurado no servidor remoto
    • Comandos: find, scp, ssh, sftp

EOF
}

# =============================================================================
# PONTO DE ENTRADA
# =============================================================================

# Verifica se foi solicitada ajuda
if [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
    show_help
    exit 0
fi

# Verifica comandos especiais
if [[ "${1:-}" == "--create-config" ]]; then
    echo -e "${COLOR_CYAN}Criando arquivo de configuração para credenciais SFTP...${COLOR_NC}"
    create_config_file_template
    echo -e "${COLOR_GREEN}Arquivo de configuração criado com sucesso!${COLOR_NC}"
    echo -e "${COLOR_YELLOW}Edite o arquivo ~/.config/sftp_credentials e adicione suas credenciais.${COLOR_NC}"
    exit 0
fi

if [[ "${1:-}" == "--test" ]]; then
    echo -e "${COLOR_CYAN}Testando conectividade SSH/SFTP...${COLOR_NC}"
    
    # Usar valores padrão para teste
    remote_host="${DEFAULT_REMOTE_HOST}"
    sftp_user="${DEFAULT_SFTP_USER}"
    
    log_info "Testando conectividade com:"
    log_info "  Servidor: $remote_host"
    log_info "  Usuário SFTP: $sftp_user"
    
    # Testa conectividade SSH
    if validate_remote_connection "$remote_host"; then
        # Testa conectividade SFTP
        if validate_sftp_connectivity "$remote_host" "$sftp_user"; then
            echo -e "${COLOR_GREEN}✓ Todos os testes de conectividade passaram!${COLOR_NC}"
            exit 0
        else
            echo -e "${COLOR_RED}✗ Falha no teste de conectividade SFTP${COLOR_NC}"
            exit 1
        fi
    else
        echo -e "${COLOR_RED}✗ Falha no teste de conectividade SSH${COLOR_NC}"
        exit 1
    fi
fi

# Executa função principal
main "$@"