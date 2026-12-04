# Backup de recuperacao criptografado — fila temporaria

O instalador manual reutiliza o SecureString solicitado no inicio pelo SDK
Crypto. As tarefas 20 e 21 preservam a geracao, backup local e Znuny; o
backup de rede passa a ser um envelope SDK Crypto autenticado, nunca TXT
em texto puro. Nao depende de HTTPS nem de gravador central ativo.

Destino: \\fileserver\SDK\Softwares\Instalacao_automatizada\logsenha\pendentes

Cada envelope PC-GUID.txt.enc.json contem, criptografados, o identificador
PC-GUID.txt, UTC ISO 8601 e os mesmos bytes UTF-8 com BOM e terminador de
linha que eram usados no TXT. As duas tentativas reutilizam o mesmo ID e
envelope, com publicacao por renomeacao no mesmo diretorio sem sobrescrever.
A extensao .txt faz parte apenas do identificador. Nao cria TXT de rede.
A senha mestra nao e gravada. Se faltar chave, acesso SMB ou houver erro,
o instalador registra aviso generico e preserva backup local e Znuny.
O Intune nao solicita senha: ate definir um provedor privado para fornecer
RecoveryMasterPassword como SecureString no mesmo processo, nao tem
backup de rede; a integracao Znuny automatica continua como antes.
O mecanismo original de credenciais Intune nao fornece essa chave.

## Fileserver

Crie a pasta pendentes, se a identidade dos operadores nao puder cria-la.
Restrinja permissoes de escrita, leitura e exclusao por ACL: criptografia
protege conteudo, mas nao impede apagar arquivos nem ocultar metadados.
A identidade SMB precisa conseguir gravar e renomear na pasta; a credencial
usada pelo bootstrap para copiar o SDK nao e reaproveitada automaticamente.
Nao conceda escrita no banco de consulta aos clientes.
Revise e retire os TXT antigos em claro segundo o procedimento de retencao
e rotacione credenciais anteriormente expostas. Nao os apague antes de
confirmar a migracao. O backup local original continua como antes.

## Importacao manual para o banco existente

Os novos envelopes NAO aparecem no Ler-LogSenha.ps1 ate importacao.
O banco historico e o leitor atual nao precisam de alteracao de esquema.
O importador utiliza a DLL e o mesmo formato do ImportadorLogSenha.cs.
O script Importar-Pendentes.ps1 deve ser executado por um unico operador
autorizado, em PowerShell 5.1 x64, em maquina Windows de escrita. Mantenha
uma copia de seguranca do historico. Crie pasta de disco fixo local com ACL
restrita, separada fisicamente do compartilhamento de consulta. Copie a
DLL e o modulo SDK Crypto para pastas locais protegidas. Exemplo, com
caminhos locais ilustrativos:

    & .\50-Integracoes\Recuperacao\Importar-Pendentes.ps1 -DatabasePath C:\Recuperacao\logsenha.db -DllPath C:\Recuperacao\e_sqlcipher.dll -SdkModulePath C:\Recuperacao\SDK.Crypto.psm1

A senha mestra e solicitada mascarada. Na primeira execucao, o script
valida e copia a base de consulta existente, sem criar base vazia.
Nas proximas, preserva o banco ativo e exige consistencia de hashes com
a copia publicada. Abra somente a copia de consulta pelo UNC, para leitura.
O importador valida a chave antes de gravar, usa transacoes SQLCipher
BEGIN IMMEDIATE, insercao parametrizada e verificacao do ID/data/BLOB.
Reimportar o mesmo envelope nao duplica nem sobrescreve historico.
Fecha o banco, recusa sidecars e publica a copia criptografada via
File.Replace no mesmo diretorio do destino. Se falhar, preserve tanto a
base ativa quanto a copia anterior e os envelopes. Caso os hashes divirjam,
reconcilie administrativamente antes de nova importacao. Nao restaure uma
copia antiga por cima da base ativa. Os envelopes sao mantidos criptografados
mesmo apos a importacao, para recuperacao adicional; arquive conforme
procedimento aprovado depois de confirmar a publicacao. Nao rode mais de
um importador ou gravador em maquinas diferentes.

O gravador HTTPS central do piloto fica reservado para futura implantacao;
nao e chamado pelo instalador nesta versao. Nenhuma configuracao de URL
e necessaria agora.

## Testes

Em processo PowerShell 5.1 x64 separado, com DLL e SDK de laboratorio:

    & .\85-Ferramentas\Diagnosticos\Testar-Recuperacao.ps1 -DllPath C:\Teste\e_sqlcipher.dll -SdkModulePath C:\Teste\SDK.Crypto.psm1

Opcional: acrescente -ReaderPath C:\Teste\Ler-LogSenha.ps1, mantendo o
ImportadorLogSenha.cs junto do leitor. O teste usa somente fixtures:
historico, senha incorreta, BLOB original, reimportacao, duas geracoes,
snapshot e ausencia de TXT. O importador real e SMB precisam de piloto.
Nao versionar DLL, base, envelopes, chave ou credenciais reais.
