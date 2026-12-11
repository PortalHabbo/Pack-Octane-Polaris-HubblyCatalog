# Pack Octane + Polaris + Catálogo Hubbly

Instalador automático de um Habbo Hotel retrô para **Windows 10/11**, feito pelo [PortalHabbo](https://portalhabbo.me).

Com um único comando no PowerShell você instala e configura:

- **Polaris Emulator**, o emulador
- **Octane**, o client Nitro em HTML5
- **Octane CMS**, o site do hotel em Node.js
- **Catálogo Hubbly**, com mobis, roupas, pets e o SQL do catálogo
- **MariaDB**, o banco de dados, como serviço do Windows (não precisa de Laragon nem XAMPP)

No final, o hotel fica rodando em `http://localhost:8080`.

---

## Instalação rápida

1. Abra o **PowerShell como administrador** (clique com o botão direito no Iniciar → **Terminal (Admin)** ou **Windows PowerShell (Admin)**). Funciona no PowerShell que já vem no Windows e no [PowerShell 7](https://github.com/PowerShell/PowerShell/releases).
2. Cole o comando:

```powershell
irm https://raw.githubusercontent.com/PortalHabbo/Pack-Octane-Polaris-HubblyCatalog/refs/heads/main/instalar-hotel.ps1 | iex
```

3. Aguarde. A primeira instalação leva alguns minutos, porque o catálogo tem cerca de 2 GB.

> Se preferir, baixe o `instalar-hotel.ps1` e rode:
>
> ```powershell
> Set-ExecutionPolicy -Scope Process Bypass
> .\instalar-hotel.ps1
> ```

---

## Depois da instalação

1. **Ligue o hotel** pelo atalho **Iniciar Hotel** na área de trabalho (ou `C:\Hotel\iniciar-hotel.bat`). Ele confere o MariaDB, liga o Polaris, liga o CMS e abre o navegador.
2. **Crie sua conta** em `http://localhost:8080`. Use sempre `localhost`, nunca `127.0.0.1`.
3. **Vire administrador:**

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/PortalHabbo/Pack-Octane-Polaris-HubblyCatalog/refs/heads/main/instalar-hotel.ps1))) -SetAdmin SeuNick
```

Saia e entre de novo no site para o cargo valer.

---

## O que o instalador faz

| Etapa | O que acontece |
| --- | --- |
| 1. Programas | Instala pelo winget o que faltar: Git, Node.js LTS, Java 25 (Temurin) e ativa o Corepack (Yarn 4) |
| 2. Banco de dados | Instala o MariaDB 11.8 como serviço, cria o banco `habbo` e o usuário `hotel` com senha aleatória |
| 3. Downloads | Baixa o Polaris (jar + Assets), Octane, Octane Renderer, Octane CMS e nitro-converter |
| 4. Polaris | Gera o `config.ini` (banco, backup com `mariadb-dump`, senha do RCON) |
| 5. Primeira execução | Liga o Polaris uma vez para ele criar as tabelas |
| 6. Catálogo | Baixa o pack Hubbly, importa o SQL e corrige as colunas que o catálogo deixa desatualizadas |
| 7. hotel-files | Monta a pasta de assets: catálogo, emblemas, imagens, textos em português do Habbo BR e efeitos |
| 8. Client | Configura e compila o Octane e publica em `client/nitro` |
| 9. CMS | Configura o `.env`, aplica a correção do build no Windows e compila o site |
| 10. Atalho | Cria o `iniciar-hotel.bat` e o atalho na área de trabalho |

Pode rodar o instalador de novo quando quiser: o que já foi feito é pulado.

---

## Pastas

```text
C:\Hotel\
├── Polaris\                 emulador (.jar e config.ini)
├── Polaris-Emulator\        Assets e config example do Polaris
├── Octane\                  código do client
├── Octane-Renderer\
├── Octane-CMS\              site do hotel
│   └── public\
│       ├── client\nitro\    client compilado
│       └── hotel-files\     mobis, roupas, pets, imagens, textos...
├── nitro-converter\
├── Catalogo\                pack Hubbly extraído
├── iniciar-hotel.bat
├── credenciais.json         senhas do banco (só administradores leem)
└── instalacao.log
```

## Portas

| Porta | Uso |
| --- | --- |
| 3306 | MariaDB |
| 2096 | WebSocket do Polaris (client) |
| 3000 | Polaris (jogo) |
| 3001 | RCON do Polaris |
| 8080 | Octane CMS (site) |

---

## Parâmetros

Use só se precisar mudar algo. Exemplo:

```powershell
.\instalar-hotel.ps1 -CmsPort 8081
```

| Parâmetro | Padrão | Para que serve |
| --- | --- | --- |
| `-HotelDir` | `C:\Hotel` | Pasta principal |
| `-CmsDir` | `C:\Hotel\Octane-CMS` | Pasta do site |
| `-CatalogDir` | `C:\Hotel\Catalogo` | Pasta do catálogo |
| `-CatalogUrl` | Google Drive do PortalHabbo | Link do `.zip` do catálogo |
| `-CatalogSql` | maior `.sql` do catálogo | Arquivo SQL a importar |
| `-PolarisJar` | última versão do Releases | Usar um `.jar` que você já tem |
| `-MariaDbSeries` | `11.8` | Versão do MariaDB |
| `-MariaDbBin` | — | Usar um MariaDB/MySQL que já existe (Laragon, XAMPP) |
| `-DbRootPassword` | — | Senha do root desse MariaDB existente |
| `-CmsPort` | `8080` | Porta do site |
| `-SetAdmin` | — | Dá cargo de administrador a um usuário |
| `-SkipPrereqs` | — | Não instala programas (Git, Node, Java) |

**Dica:** para não baixar o catálogo de novo numa reinstalação, coloque o zip em `C:\Hotel\downloads\catalogo-hubbly.zip` antes de rodar.

---

## Problemas comuns

| Problema | Solução |
| --- | --- |
| `The '<' operator is reserved for future use` | O GitHub ainda está entregando uma versão antiga (cache). Espere alguns minutos e rode de novo |
| `Já tem outro MySQL/MariaDB usando a porta 3306` | Feche o Laragon/XAMPP ou use `-MariaDbBin` e `-DbRootPassword` |
| O Google Drive não libera o download | Baixe o pack manualmente e salve como `C:\Hotel\downloads\catalogo-hubbly.zip` |
| `Invalid SSO ticket` ao entrar no hotel | Depois de reiniciar o emulador, entre de novo pelo site |
| Imagens do hotel view não mudam | Digite `:update_hotel_view` no hotel ou reinicie o Polaris |
| Algo deu errado | Veja `C:\Hotel\instalacao.log` |

---

## Arquivos extras

- A pasta [`hotel-files`](hotel-files) deste repositório é copiada por cima da `hotel-files` do hotel durante a instalação. Ela traz os arquivos que faltam no catálogo, como `HabboAvatarActions.json` e as imagens do Habbo Stories.
- O arquivo [`client-config/pets.json`](client-config/pets.json) é copiado para a configuração do client Octane antes da compilação. Ele liga cada tipo de pet do catálogo Hubbly (incluindo os customizados) ao arquivo `.nitro` certo.

## Projetos usados

- [Polaris Emulator](https://github.com/duckietm/Polaris-Emulator)
- [Octane](https://github.com/duckietm/Octane), [Octane Renderer](https://github.com/duckietm/Octane-Renderer) e [Octane CMS](https://github.com/duckietm/Octane-CMS)
- [nitro-converter](https://github.com/billsonnn/nitro-converter)
- [MariaDB](https://mariadb.org)

Tutoriais e novidades em **[portalhabbo.me](https://portalhabbo.me)**.
