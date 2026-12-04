# Banco de recuperacao criptografado (piloto)

## Contrato

O instalador nao abre logsenha.db pelo UNC, nem grava TXT no compartilhamento.
A copia local de senhas do equipamento e a integracao Znuny permanecem como
antes. A tarefa 20 envia um registro quando houve alteracao local confirmada
de Imagem ou BIOS; a tarefa 21 envia o registro da BIOS que conseguiu criar.
Cada evento usa PC-GUID.txt, timestamp UTC ISO 8601 e os bytes do bloco TXT
anterior, com BOM UTF-8 e terminador de linha do Windows PowerShell 5.1.
O nome inclui o equipamento para busca no leitor existente. Nao reescreve
registros migrados. Duas tentativas HTTP da mesma operacao usam o mesmo
envelope, ID, timestamp e BLOB. Nao existe fila persistente de reenvio entre
execucoes: em caso de falha definitiva, confira o backup local e o Znuny.

## Compatibilidade com os arquivos ja implantados

O ImportadorLogSenha.cs existente usa sqlite3_key com a senha em UTF-8,
sqlite3_open_v2 e a tabela registros (arquivo TEXT PRIMARY KEY,
alterado_utc TEXT NOT NULL, conteudo BLOB NOT NULL). O gravador segue
o mesmo contrato, sem migracao de esquema, sem mudar parametros de cipher
e sem recriar o historico. O leitor consulta o nome arquivo por trecho
e interpreta o BLOB como texto com deteccao de BOM; os novos registros
PC-GUID.txt mantem esse formato. A extensao .txt e apenas um identificador
no banco, nao um arquivo de rede.

A DLL fornecida foi inspecionada estaticamente: PE x64 com os exports
necessarios, inclusive sqlite3_key, sqlite3_busy_timeout e as operacoes
de prepared statement. O arquivo logsenha.db fornecido tem 229376 bytes
e nao tem o cabecalho SQLite em claro. Isso nao comprova a chave,
integridade ou abertura real. Nenhum dos arquivos privados enviados
deve entrar no repositorio publico. Preserve Ler-LogSenha.ps1,
ImportadorLogSenha.cs, e_sqlcipher.dll e logsenha.db na pasta de consulta.

Se o proprio fileserver for Windows e puder hospedar o gravador, use
uma pasta local de disco fixo separada da pasta de consulta. Caso
contrario, use outra maquina Windows autorizada. A copia UNC continua
somente leitura para os operadores.

## Implantacao do gravador (obrigatoria antes de liberar a main)

1. Escolha UMA maquina Windows para escrita. Instale o e_sqlcipher.dll x64
   da mesma distribuicao/versao/configuracao usada para criar o banco
   existente, e SDK.Crypto.psm1, em pastas locais com ACL administrativa.
2. Preserve uma copia de seguranca do banco historico, verifique a chave e
   copie o logsenha.db existente para o disco fixo local do gravador com
   o leitor/gravador anterior parado. Nunca inicialize um banco vazio em
   producao. O arquivo local passa a ser a fonte de verdade; o UNC e apenas
   copia de consulta. Nao permita que outro processo escreva o banco ativo
   ou substitua a copia publicada. O inicio exige hashes SHA-256 iguais
   entre banco ativo e copia de consulta para proteger o historico. Se uma
   interrupcao deixou o ativo mais recente, pare e reconcilie as duas bases
   administrativamente antes de reiniciar; nao restaure uma copia antiga
   por cima do banco ativo. Restrinja o UNC a leitura para operadores
   e escrita somente para a identidade do gravador.
3. Configure HTTPS no HTTP.sys para o FQDN e porta escolhidos, com certificado
   confiavel, URL ACL para a conta de servico, SPN/Negotiate e firewall.
   Crie um grupo AD restrito para os operadores e identidades de maquinas
   autorizados a enviar. Configure o SID desse grupo. A conta de servico
   deve poder escrever no banco local e publicar a copia UNC, mas nao
   precisa ser administradora. Use Windows PowerShell 5.1 x64.
4. Inicie o script Iniciar-GravadorCentral.ps1 na maquina central, com os
   parametros Prefix (https://FQDN:PORTA/recovery/), DatabasePath (caminho
   fixo local de logsenha.db), DllPath, SdkModulePath, AllowedGroupSid e
   SenhaMestra (SecureString da mesma senha que abre o JSON da API).
   Exemplo de obtencao local: $master = Read-Host 'Senha mestra' -AsSecureString.
   Forneca a variavel, nao a senha em argumentos literais, logs ou arquivos.
   Para servico nao interativo, configure um provedor de segredo aprovado
   vinculado a identidade do gravador; ainda nao esta definido.
5. No JSON privado Znuny, adicione recoveryWriterUrl com a URL HTTPS real
   do gravador; recriptografe a configuracao manual. O cliente utiliza
   autenticacao integrada Windows (UseDefaultCredentials), TLS e envelope
   autenticado SDK Crypto, sem redirecionamentos. O endpoint aceita apenas
   POST /recovery/ com autenticao Negotiate e membro do grupo autorizado.
   Extended Protection e obrigatoria. Equipamentos fora do dominio/identidade
   local Imagem podem nao autenticar; valide esse fluxo no piloto. A credencial
   SMB usada para copiar o SDK nao e reaproveitada para HTTP.
6. No Intune, o mecanismo anterior de credenciais da API continua intacto.
   A origem nao interativa da senha mestra do backup ainda precisa ser
   definida. O executor aceita RecoveryMasterPassword como SecureString
   opcional de um chamador privado NO MESMO PROCESSO (nunca argumento textual
   de powershell.exe). Nenhum pacote atual fornece esse parametro. Ate definir
   o provedor, a tarefa 21 informa backup pendente sem abrir prompt.
   O JSON privado automatico tambem precisa da URL e identidade autenticada.
7. Execute os testes ficticios e piloto antes de publicar na main. Teste
   tambem o leitor atual, a autenticacao real, a versao SQLCipher, a copia
   atomica SMB, bloqueio de arquivo pelo leitor e recuperacao de falhas.

## Gravacao e copia de consulta

O gravador serializa requisicoes e mantem lock exclusivo local. Abre o banco
existente sem permissao de criacao; verifica cipher_version e sqlite_master
com a senha antes de inserir. Usa BEGIN IMMEDIATE / INSERT OR IGNORE com
parametros / verificacao de igualdade do registro / COMMIT ou ROLLBACK.
ID repetido com bytes ou data diferentes e rejeitado. O journal e DELETE,
temp_store MEMORY, synchronous FULL. Fecha o banco antes de copiar e recusa
publicar se houver sidecars. Publica somente a copia criptografada, por
arquivo temporario no mesmo diretorio e File.Replace atomico. Se a troca
SMB falhar, conserva a copia anterior e informa falha, mesmo se a transacao
local ja tiver sido confirmada; retry idempotente tenta publicar novamente.
Nao use SQLCipher ou SQLite diretamente no UNC para escrita.

Destino de consulta:

    \\fileserver\SDK\Softwares\Instalacao_automatizada\logsenha\logsenha.db

A resposta HTTP de sucesso confirma ID e publicacao. Nao expor o BLOB,
a senha mestra ou excecoes brutas. Nao habilitar captura de corpos HTTP
ou instrumentacao de dados sensiveis no gravador. Strings .NET em memoria
nao permitem garantia de zeragem integral; referencias e buffers sao
descartados quando possivel.

## Testes

Em um processo PowerShell 5.1 x64 de laboratorio, com DLL e modulo privados
de teste (nao usa a senha real nem a rede):

    & .\85-Ferramentas\Diagnosticos\Testar-Recuperacao.ps1 -DllPath C:\Teste\e_sqlcipher.dll -SdkModulePath C:\Teste\SDK.Crypto.psm1

Para incluir o leitor original no teste, mantenha Ler-LogSenha.ps1 e
ImportadorLogSenha.cs juntos em uma pasta de laboratorio e acrescente:

    -ReaderPath C:\Teste\Ler-LogSenha.ps1

O teste fornece explicitamente o banco ficticio, a DLL e a senha ficticia
ao leitor. Confere a busca de duas geracoes do mesmo equipamento, o
historico, a decodificacao do BLOB e a rejeicao de senha incorreta, sem
usar ou alterar o banco real. Execute em processo novo.

Cenarios: historico, chave errada, colisao, retry apos commit, nova geracao,
bytes UTF-8, copia criptografada, ausencia de TXT, Intune sem chave e logs
sanitizados. O HTTP e simulado; a autenticacao e a substituicao atomica UNC
precisam de teste de integracao separado.
