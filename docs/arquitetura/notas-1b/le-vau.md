# Notas da Fase 2 — Le Vau

**Data:** 20/12/2026 · **Agente:** Le Vau · **Peça:** `PlannerPromptBuilder` e `StreamingPlanParser`

## 1. Escopo implementado

- `Sources/VersaillesRuntime/Planner/PlannerPromptBuilder.swift`
  - Monta `GenerationRequest` com mensagem `system` de gramática/política de saída e mensagem `user` com `Transcript` final, snapshot AX compacto, histórico redigido e metadados da imagem opcional.
  - Anexa `ImagePayload` como `ContentPart.image` quando presente.
  - Poda elementos por relevância dentro de `snapshotTokenBudget`, emitindo os escolhidos na ordem original do snapshot.
- `Sources/VersaillesRuntime/Planner/StreamingPlanParser.swift`
  - Consome `AsyncThrowingStream<GenerationEvent, Error>` do contrato e também aceita `AsyncStream<GenerationEvent>` em overload de teste/adaptação.
  - Emite `PlannedStep` assim que cada linha termina: ação canônica (`origin = .planner`), controle (`done`/`ask`) ou erro de linha.
  - Valida a ação com `Action.init?(line:)`, `validate()` e conferência de todas as referências `.element` contra o snapshot vigente.
  - Cancela a tarefa que consome o stream do gerador quando o consumidor cancela o stream de saída.
- `docs/arquitetura/planner.md`
  - Desenho da peça, gramática proposta de controle e integração com o ciclo observar → agir de `ciclo.md`.
- `Tests/VersaillesRuntimeTests/Planner/`
  - Cobertura de fragmentação arbitrária, emissão antes do fim, CRLF, ruído, limite de linhas inválidas, `@eN` inexistente em todos os tipos de ação endereçada a elemento, `done`, `ask`, flush sem newline final, cancelamento, histórico redigido, orçamento do snapshot, escaping/truncamento e escape de ações AX.

## 2. Decisões de implementação

- **`done` e `ask` são terminais.** Depois de emitir um desses controles, o parser encerra o plano e ignora o restante da geração. Isso evita executar texto posterior que o modelo não deveria ter produzido.
- **`ask` exige pergunta citada e não vazia depois de trim de espaços.** Escapes aceitos são os mesmos das strings canônicas: `\\`, `\"`, `\n`, `\t` e `\r`.
- **Controles ficam fora de `Action`.** Nenhum contrato congelado foi alterado.
- **CRLF exige busca por `Character`, não `range(of: "\n")`.** Em Swift, CRLF é um único extended grapheme cluster; `range(of: "\n")` não encontra o LF dentro dele. O parser procura explicitamente `"\r\n"` ou `"\n"` iterando caracteres. Como a concatenação de strings reagrupa `\r` + `\n` mesmo quando chegam em deltas separados, a fragmentação SSE não contorna isso.
- **Estimativa de token é conservadora e portátil.** O builder usa bytes UTF-8 divididos por três, mais um token por linha. Não há contador exato comum a todos os provedores; o contrato é apenas não estourar a estimativa local.
- **Relevância não reordena a saída.** A seleção para caber no orçamento é feita por score, mas as linhas escolhidas são serializadas na ordem original do snapshot para preservar contexto espacial/estrutural.
- **Sem teto artificial de saída por padrão.** `maxOutputTokens` fica `nil` na configuração padrão; quem integra pode limitar, mas um plano com texto longo a compor não deve ser truncado por um número mágico do builder. O parser mantém apenas uma proteção de memória configurável de 64 KiB por linha física, bem acima de um plano comum.
- **Nomes de ações AX são citados e escapados** em `actions=[...]`, nunca concatenados crus. Isso preserva o nome exato para `element-action` sem permitir que newline ou aspas vindas de um app quebrem a linha compacta do elemento.
- **IDs de elementos usam o token canônico da linha de ação.** Em geral são `@eN`; se contiverem espaço, aspas ou barra invertida, o builder os serializa citados e escapados, forma que `Action.init?(line:)` já aceita e que o modelo pode copiar exatamente.
- **Preview de erro não copia payload.** `PlannerLineError.linePreview` é estrutural: comando canônico reconhecido (ou `<unrecognized>`) mais tamanho em bytes. Uma linha como `type "senha" @e99` pode ser validada como ação e falhar só pela referência inexistente; mesmo uma variante malformada sem aspas não deve expor o texto no erro. Pelo mesmo motivo, o motivo do erro conta quantas referências faltam, sem copiar o identificador inventado pelo modelo.
- **Ruído ignorado não conta como erro.** Linhas vazias, cercas de código e comentários `#`/`//` são tolerados; prosa e linhas malformadas contam no limite de inválidas consecutivas.

## 3. Limites conhecidos

- O parser não sabe se uma ação é semanticamente correta nem segura; SafetyGate e executor ficam na peça do ciclo.
- IDs de elementos valem apenas para o snapshot passado ao parser. O coordenador precisa re-observar e criar nova iteração após mudanças de UI.
- O orçamento do snapshot cobre somente as linhas de elementos, não cabeçalho, transcript, histórico ou imagem.
- O prompt informa os limites de 12 passos/90 s, mas quem impõe esses limites é o coordenador do ciclo.

## 4. Pedidos de contrato

Nenhum nesta peça. Os contratos atuais foram suficientes.

## 5. O que depende do Gabriel

Nada nesta entrega.

## 6. Rodada R4 de contratos

- `HTTPRequest` agora tem `Encodable` manual redigido. A serialização serve para fixture/diagnóstico, não para reenvio: cabeçalhos sensíveis decodificados podem ser o literal `<redacted>`. O transporte real continua usando a requisição em memória.
- `PermissionStatus.unknown` representa a ambiguidade das APIs booleanas de permissão do macOS sem enfraquecer a política fail-closed. O fake sem roteiro espelha essa distinção.
- `VersaillesError.system(operation:code:)` separa falhas de OSStatus/Keychain de `unsupported`. Use rótulos estáveis como `keychain.write`; nunca coloque segredo, nome de item, caminho ou entrada da pessoa em `operation`.
- A mudança exigiu ajustes mínimos fora da base própria, registrados em `contratos-notas.md` e no relatório ao orquestrador.
- Por acréscimo do orquestrador, esta mesma entrega também centralizou as dependências novas da composição do app no `Package.swift`: Mac → Runtime; App → Runtime/Platform; MacTests → Runtime.

