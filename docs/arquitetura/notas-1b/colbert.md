# Notas Fase 1b — Colbert (FastPath + DecisionProviders Jev/Gemini)

**Data:** 19/12/2026 · **Cópia de trabalho:** `~/work/versailles-colbert/` · Build scratch: `~/.versailles-build/colbert`

## O que foi entregue

### 1. FastPath portátil (`Sources/VersaillesCore/FastPath/`)

Arquitetura conforme `docs/arquitetura/fastpath.md` §3 — quatro etapas, sem rede:

| Arquivo | Papel |
|---|---|
| `FastPathDecision.swift` | `FastPathDecision` (addressed/stop/route/actions/reason), `FastPathRoute`, `FastPathReason` |
| `StopPhrases.swift` | §3.1 parar: frases exatas e ancoradas pt/EN, só turno final, com pergunta/negação/citação → não para |
| `Addressing.swift` | §3.2 endereçamento: wake word "Versailles" explícita, sessão aberta + forma de comando, declarativa com wake word → decision |
| `Normalizer.swift` | §3.3 normalização: minúsculas, acentos, pontuação, números por extenso pt/EN, aliases de URL |
| `CommandGrammar.swift` | §3.4 gramática → ações canônicas (§4: `press`/`scroll`/`click`/`type`/`open`/`open-url`) |
| `FastPathEngine.swift` | orquestra stop → addressing → gramática → escalação (decision/planner) |

**Corpus:** `Tests/VersaillesCoreTests/FastPath/FastPathCorpusTests.swift` roda os **254 casos** de `docs/arquitetura/fastpath-corpus.jsonl` (161 local · 36 planner · 33 ignore · 24 decision) comparando rota, `stop`, `addressed` e linhas canônicas. **254/254 verde.** O harness também cobre stop parcial, wake word nua, citação, conversa paralela e compostos→planner.

**Latência medida** (`FastPathPerformanceTests`): 254 falas em **~19 ms → ~0,08 ms/fala** (teto do teste: < 5 ms/fala). Bem abaixo do orçamento local (~110 ms fim-a-fim de `fastpath.md` §2).

Regras de escalação implementadas (§5): composto com "e"/"and" → planner; quantificado ("abre 3 abas") → decision; alvo ambíguo/ausente ou nomeado só por descrição ("fecha o app que está travado", "acha o botão de enviar") → decision; scroll com cauda sequencial ("e rola pra cima depois", "and scroll up after that") → decision; "fecha tudo"/"close everything" → planner; referência sem comando ("de novo", "outra vez, por favor") → decision.

### 2. DecisionProviders (`Sources/VersaillesProviders/Decision/`)

| Arquivo | Papel |
|---|---|
| `DecisionSupport.swift` | mapeamento compartilhado pergunta↔wire e resposta↔`DecisionAnswer` (noul/score/choice/box), JSON, erro HTTP com redator |
| `JevDecisionProvider.swift` | `POST /v1/systemone`, corpo `{model, state, questions, assets?}`; imagens em `assets` com **base64 puro** (sem `data:`) + header `TypeSafe-Danger-Zone-Images`; agrupamento em 1 chamada |
| `GeminiDecisionProvider.swift` | `POST /v1beta/decisions`, corpo `{model, input, questions}`; texto-only → string, multimodal → blocos `{type, data, mime_type}`; chave só no header `x-goog-api-key` |

Ambos: `DecisionProvider` completo (limits, `warmUp()` com pergunta mínima), timeout via `HTTPRequest`, limite de perguntas validado **antes** de qualquer chamada, erros mapeados para `VersaillesError` (HTTP com preview redigido via `Redactor`, timeout/network propagados, decoding para respostas malformadas). O wire segue o medido no `bench/DecisionBench` (`Clients.swift`) e em `docs/pesquisa/latencia-jev.md` (sessão HTTP/2 reaproveitada = `URLSessionTransport` único, perguntas agrupadas).

**Testes** (`Tests/VersaillesProvidersTests/Decision/`, sobre `MockHTTPTransport`, sem rede):
- Jev: batch em 1 chamada decodificando noul/choice/score + usage; assets de imagem (base64 puro `"AQID"`, header ligado, box normalizado 0…1 → `Rect`+confiança); HTTP 429 com preview redigido (`api_key=<redacted>`); timeout; rejeição acima de `maxQuestions` sem enviar.
- Gemini: entrada texto como string; blocos multimodais (image/audio/text) com base64 puro; critério `none` para `allowNone`; HTTP 500 redigido; timeout; limite de perguntas.
- Live opcionais em `LiveDecisionProviderTests` atrás de `VERSAILLES_LIVE=1` (Jev `jev-1.16.0`, Gemini `gemini-decision-2`), chaves só do ambiente.

## Drift de contrato encontrado (não escondido)

O corpus congela grafias **anteriores** ao `KeyName` final em `Sources/VersaillesCore/Model/Actions.swift`. A FastPath emite apenas ações que o codec aceita; o harness normaliza as grafias legadas conhecidas. Drift restante, por ordem de importância:

1. **Volume sem tecla (6 casos do corpus).** `aumenta/abaixa o volume`, `tira o som` esperam `press volup` / `press voldn` / `press volumute`, mas `KeyName` **não tem nenhuma tecla de volume** — logo nenhuma linha `press` canônica existe para elas (confirmado em `Actions.swift:20` e na validação `isValidKeyName`). Tratamento atual: a gramática roteia esses comandos como `.local` com razões dedicadas `volumeUp`/`volumeDown`/`volumeMute` (`FastPathReason`) e **zero ações** — nunca emite uma tecla que o codec rejeita. O teste do corpus reconhece o drift pela razão e marca os casos explicitamente.
   **Pedido de contrato (Le Vau):** adicionar `volup`/`voldn`/`volumute` (ou equivalentes) a `KeyName` — ou expor volume como ação não-tecla — para a FastPath poder fechar esses 6 casos localmente com ação real. Até lá, o runtime deve tratar `route=.local` com razão de volume e ações vazias como "intenção ok, sem saída canônica" (não executar nada silenciosamente).
2. **Grafias legadas normalizadas no harness** (equivalências documentadas, não drift de rota): `press pagedown`→`page-down`; `scroll @focused …`→`focused …`; `cmd+[`→`cmd+left-bracket`; `cmd+plus`→`cmd+equal`; ordem de modificadores do corpus (`cmd+shift`)→ordem canônica do codec (`shift+cmd`, conjunto `ctrl+opt+shift+cmd`).

## Adiados (registrado, conforme o brief)

- **OpenAI e OpenRouter como DecisionProviders:** a pesquisa (`provedores.md`) só documenta endpoint/tipos/limites; **não há esquema exato de pergunta/resposta medido** (como há para Jev/Gemini no bench). Ficam adiados nas notas deliberadamente — implementar sem o wire medido seria inventar protocolo. `DecisionRequest`/`DecisionResponse` já são portáveis; quando o esquema for medido, basta um novo arquivo em `Decision/` reusando `DecisionSupport`.
- **Exportar a FastPath como target separado:** o brief permite, mas mantive dentro de `VersaillesCore` (a gramática emite `Action` do core; separar só criaria ciclo de dependência). `FastPath/` é uma pasta própria e destacável se o orquestrador preferir.
- **Live smoke:** não executado nesta sessão (exige `VERSAILLES_LIVE=1` + chaves no ambiente); os testes estão prontos e desabilitados por padrão.
- **Hedging/warm-up periódico:** a medição de latência mostrou ganho ~zero; `warmUp()` existe mas não disparamos ping periódico.

## Verificação

- `swift test --scratch-path ~/.versailles-build/colbert --jobs 2 --filter "FastPath|JevDecisionProvider|GeminiDecisionProvider|LiveDecisions"` → **13/13 verdes** (corpus 254/254; bench 0,08 ms/fala).
- Suíte completa do pacote: **108 testes verdes** nas demais áreas; **3 falhas** em `PortableScriptTests` (20 issues) — pré-existentes e **fora das minhas áreas**: o script `scripts/check-portable.sh` atual não contém a lógica de traps/comentários que os testes (sincronizados de outro agente) esperam. Confirmei separadamente: `sh scripts/check-portable.sh` passa (exit 0) e não há import proibido em `FastPath/` nem em `Decision/`. Não alterei o script nem os testes alheios.
