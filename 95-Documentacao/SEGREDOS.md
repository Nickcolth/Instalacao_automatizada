# Segredos

Credenciais reais nao devem ser publicadas no repositorio.

O GitHub contem somente:

```text
60-Segredos\Znuny-Producao.config.exemplo.json
```

O pacote privado do Intune inclui:

```text
Fonte\Segredos\Znuny-Producao.config.json
```

Durante a instalacao, o arquivo e copiado para:

```text
C:\ProgramData\ImagemTI\Instalador\Segredos\Znuny-Producao.config.json
```

Fonte privada no fileserver:

```text
\\fileserver\SDK\Softwares\Instalacao_automatizada\Znuny\Znuny-Producao.config.json
```

Use `Host`, `UserLogin` e `Password`. O JSON de tres campos ja usado na consulta
continua compativel. As outras opcoes do exemplo sao opcionais. Nao envie o JSON
preenchido para o GitHub: publique somente o exemplo com login e senha vazios.

## Modo manual: SDK Crypto

Os tres arquivos privados ficam juntos em:

    \\fileserver\SDK\Softwares\Instalacao_automatizada\Znuny\
        Desproteger-Credenciais.ps1
        SDK.Crypto.psm1
        Znuny-Producao.config.enc.json

O leitor e invocado no mesmo PowerShell 5.1, logo apos as validacoes
iniciais do executor manual e antes das tarefas, e solicita a senha mestra
mascarada no executor; o leitor recebe o mesmo SecureString por parametro,
sem novo prompt, e a referencia e reutilizada no backup de recuperacao.
Retorna o objeto com Host, UserLogin e Password (strings
obrigatorias), mantendo os campos opcionais. As tarefas 19, 20 e 21
compartilham uma unica leitura em memoria, inclusive em caso de falha;
as referencias sao descartadas em finally. A falha impede chamadas
ao Znuny, mas nao bloqueia o restante da preparacao e os backups locais.

Quando o SMB exige outra identidade, a credencial de rede continua sendo
solicitada e somente os tres arquivos do SDK sao copiados para a pasta
temporaria desta execucao. O JSON descriptografado e a senha mestra nao
sao gravados. Nao ha fallback manual para o JSON antigo em texto puro.
Restrinja a escrita no compartilhamento: o leitor e executado como
administrador. Os arquivos historicos nao sao apagados automaticamente.

## Intune

O fluxo automatico permanece como antes. O carregador usa a copia privada
em 60-Segredos, quando disponivel, ou o JSON original no fileserver.
Nenhum prompt de senha mestra. O Znuny automatico permanece inalterado;
o backup criptografado depende de uma chave SecureString fornecida por
chamador privado. Sem ela, o backup de rede fica pendente, nunca TXT. Preserve o arquivo JSON privado utilizado
pelo Intune ate que uma migracao especifica seja aprovada.

O envio de inventario ao n8n pelo agente legado permanece separado. O nome
`Get_Topdesk.ps1` e seu hash nao sao alterados por esta migracao de senhas.
