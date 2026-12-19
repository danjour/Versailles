# Notas da Fase 1b — Racine (Geradores de texto)

Autor: Racine, 19/12/2026.

## O que foi entregue

Três conectores portáteis `GeneratorProvider`, sobre `HTTPTransport`, com streaming SSE de `GenerationEvent`, zero dependências externas e Swift 6 com concorrência estrita:

1. **`OpenAICompatibleGenerator`** (`Sources/VersaillesProviders/Generators/OpenAICompatibleGenerator.swift`)
   - Chat Completions com `stream: true` e `stream_options.include_usage: true` (configurável via `includeStreamUsage`).
   - Presets para OpenAI (`https://api.openai.com/v1`), OpenRouter (`https://openrouter.ai/api/v1`, com `HTTP-Referer`/`X-Title`), Ollama (`http://localhost:11434/v1`) e LM Studio (`http://localhost:1234/v1`).
   - Chave opcional (`Secret?`): Ollama e LM Studio não enviam cabeçalho `Authorization` quando `apiKey` é `nil` ou vazio.
   - Suporte a imagens multimodais em `data:<mime>;base64,...`.
   - Suporte a `tool_calls` fragmentados via adaptador local `generateRich(_:)` (`RichGenerationRequest` / `RichGenerationEvent`). No método do contrato `generate(_:)`, deltas de `tool_calls` são ignorados silenciosamente para não corromper linhas canônicas em `.textDelta`.

2. **`GeminiGenerator`** (`Sources/VersaillesProviders/Generators/GeminiGenerator.swift`)
   - Endpoint `POST {baseURL}/models/{model}:streamGenerateContent?alt=sse` (remove prefixo `models/` duplicado se fornecido em `model`/`modelOverride`).
   - Autenticação sempre via cabeçalho `x-goog-api-key` (nunca na query string, evitando vazamento em logs/proxies).
   - Mapeamento de `systemInstruction`, papéis `user`/`model`, imagens em `inlineData`, `generationConfig` (`maxOutputTokens`, `temperature`, `stopSequences`) e `usageMetadata` (`promptTokenCount`, `candidatesTokenCount`).
   - Partes marcadas com `thought: true` são ignoradas para não vazar raciocínio interno para o planejador.
   - Suporte a `functionCall` via `generateRich(_:)`.

3. **`AnthropicGenerator`** (`Sources/VersaillesProviders/Generators/AnthropicGenerator.swift`)
   - Endpoint `POST {baseURL}/v1/messages` (evita duplicar `/v1` se já estiver presente em `baseURL`).
   - Cabeçalhos `x-api-key` (quando configurada) e `anthropic-version` (padrão `2023-06-01`).
   - `max_tokens` obrigatório na Messages API usa `defaultMaxOutputTokens = 4096` quando `request.maxOutputTokens` é `nil`.
   - Suporte a `system`, imagens em `source` base64, `message_start`/`content_block_start`/`content_block_delta`/`content_block_stop`/`message_delta`/`message_stop`/`ping`/`error`.
   - `thinking_delta` e `signature_delta` são ignorados silenciosamente.
   - Suporte a blocos `tool_use` + `input_json_delta` fragmentados via `generateRich(_:)`.

### Infraestrutura compartilhada e fakes

- **`SSEParser`** (`Sources/VersaillesProviders/Generators/SSEParser.swift`): parser incremental byte a byte conforme a especificação SSE. Mantém buffer de bytes crus até `\r\n`, `\n` ou `\r`, preservando sequências UTF-8 multibyte (ex.: `á`, `ç`, emojis) e pares `\r\n` partidos entre chunks. Aplica limite padrão de 8 MiB por linha/evento (`VersaillesError.decoding`).
- **`GeneratorSupport`** (`Sources/VersaillesProviders/Generators/GeneratorSupport.swift`): montagem segura de URLs sem `!`, codificação/decodificação JSON, mapeamento e normalização de erros (`VersaillesError`) sempre redigidos e truncados em 300 caracteres via `Redactor.httpBodyPreview`, contagem de `timeToFirstToken` e `total`, e cancelamento imediato via `continuation.onTermination`.
- **`GeneratorToolCalls`** (`Sources/VersaillesProviders/Generators/GeneratorToolCalls.swift`): tipos locais `ToolDefinition`, `ToolChoice`, `RichGenerationRequest`, `ToolCallDelta`, `ToolCall`, `RichGenerationEvent` e `ToolCallAccumulator`.
- **`ScriptedSSEHTTPTransport`** (`Sources/VersaillesTestSupport/Fakes/Generators/ScriptedSSEHTTPTransport.swift`): fake de `HTTPTransport` com chunks em offsets arbitrários ou tamanho fixo em bytes, atrasos, `.waitUntilCancelled`, falhas no meio do stream e sincronização de cancelamento (`waitForCancellation`).

## Decisões e limites conhecidos

- **Erros no meio do stream**:
  - `OpenAICompatibleGenerator` e `GeminiGenerator` mapeiam objetos `error` com código HTTP numérico (`400..<600`) para `VersaillesError.http(status:bodyPreview:)`; caso contrário, usam `VersaillesError.providerUnavailable`.
  - `AnthropicGenerator` mapeia eventos `event: error` (ou `type: "error"`) usando `status` quando numérico (`400..<600`), ou `VersaillesError.providerUnavailable` com `<error.type>: <error.message>` redigido e truncado em 300 caracteres (sem inventar código HTTP inexistente no JSON).
- **Erros HTTP sem enquadramento SSE**: quando um servidor responde HTTP não-2xx, `URLSessionTransport` já encerra o stream com `VersaillesError.http` redigido. Se um servidor responder 200 OK com JSON cru sem nenhum evento SSE com `data:`, os três geradores agora lançam `VersaillesError.decoding` em vez de emitir `.finished` vazio.
- **Query e fragmento da `baseURL`**: ao montar o endpoint, `GeneratorSupport.makeURL` descarta quaisquer `queryItems` e `fragment` herdados da `baseURL` (evitando vazamento de chaves como `?api_key=...` na URL final). Caso algum provedor futuro precise de query fixa (ex.: `api-version` no Azure OpenAI), ela deve vir de uma opção explícita na configuração.
- **Cancelamento no meio do stream**: no `AsyncThrowingStream` do Swift, cancelar a `Task` consumidora enquanto aguarda `next()` pode encerrar o loop com `nil` antes que `finish(throwing:)` entregue `.cancelled` (embora a `Task` interna e o transporte sejam sempre cancelados imediatamente). Quando a `Task` já nasce cancelada, o stream lança `VersaillesError.cancelled` de forma determinística antes de acionar o transporte.
- **`reasoningEffort`**: enviado como `reasoning_effort` no `OpenAICompatibleGenerator`. Omitido em `GeminiGenerator` (varia entre `thinkingBudget` e `thinkingLevel` conforme o modelo) e `AnthropicGenerator` (exige bloco `thinking` com `budget_tokens`) para evitar HTTP 400 espúrio.
- **Tokens no Gemini**: `outputTokens` registra `candidatesTokenCount` de `usageMetadata` (não soma `thoughtsTokenCount`).
- **Teste ao vivo**: `LiveGeneratorTests` só é habilitado com `VERSAILLES_LIVE=1` e lê `OPENROUTER_API_KEY`, `GEMINI_API_KEY` e `ANTHROPIC_API_KEY` diretamente do ambiente, pulando silenciosamente quando a chave não está definida. Nenhuma chave é impressa ou gravada.

## Correções da revisão da Fase 1b (Saint-Simon)

Todos os achados sob escopo de `Generators/` foram tratados e travados por testes de regressão:

1. **[importante] Stream truncado sem `[DONE]` / `message_stop`** — **corrigido**: `GeneratorSupport.runStream` recebeu `requiredTerminator`; `OpenAICompatibleGenerator` exige `[DONE]` e `AnthropicGenerator` exige `message_stop`, lançando `VersaillesError.decoding` se o EOF chegar antes do terminador (sem emitir `.finished`). `GeminiGenerator` mantém EOF como fim legítimo.
2. **[importante] Segredo opaco ecoado verbatim em erros** — **corrigido**: `GeneratorSupport.preview` substitui o valor literal de `configuration.apiKey` por `<redacted>` *antes* de `Redactor.redact` e *antes* do truncamento em 300 caracteres. Aplicado em `mapErrorPayload`, `normalizeError` e `parseSSEJSON` nos três geradores.
3. **[importante] `normalizeError` sem redação/truncamento em `invalidInput`, `unsupported` e `missingCapability`** — **corrigido**: `switch` exaustivo em `VersaillesError` (sem `default:`), passando todos os casos com `String` por `preview(..., limit: 300, apiKey:)`.
4. **[importante] Query sensível da `baseURL` preservada** — **corrigido**: ambos os overloads de `GeneratorSupport.makeURL` descartam `queryItems` e `fragment` herdados da `baseURL`, mantendo apenas os `queryItems` explícitos do conector (`alt=sse` no Gemini).
5. **[menor] Corpo 200 não-SSE virando `.finished` vazio** — **corrigido**: `StreamState.sawDataEvent` rastreia se algum evento SSE com `data:` foi recebido; EOF sem nenhum evento lança `VersaillesError.decoding` nos três geradores.
6. **[menor] Modelo do Gemini sem validação de segmento único** — **corrigido**: após remover eventual prefixo `models/`, rejeita com `VersaillesError.invalidInput` se estiver vazio, for `.`, ou contiver `..`, `/`, `\`, `?`, `#` ou whitespace.
7. **[menor] `code` numérica em string no erro OpenAI** — **corrigido**: `GeneratorSupport.httpStatusValue` aceita `Int`, `NSNumber` ou `String` puramente numérica ASCII em `400..<600`; códigos simbólicos como `"rate_limit_exceeded"` permanecem em `.providerUnavailable`.
8. **[menor] `URL(string:)!` nos defaults dos presets** — **mitigado**: extraídos para constantes `public static let` únicas com comentário de invariante (evita quebrar a assinatura pública não-opcional dos presets e evita `preconditionFailure`/`fatalError`); `!` também removidos dos testes com `#require(URL(string: ...))`.
9. **[menor] `HTTPRequest: Codable` serializa `Authorization`** — **fora do escopo do Racine** (contrato em `Sources/VersaillesProviders/Contracts/HTTP.swift`, fica com o Le Vau).

Também foram endurecidos os três testes de cancelamento para verificar o término do consumidor (`caught == nil || caught == .cancelled`, refletindo a semântica de `AsyncThrowingStream` no cancelamento em voo) além do contador `cancelledStreamCount() == 1`.

### Resultado da validação pós-correções

- `./scripts/check-portable.sh` → passou (zero imports proibidos ou armadilhas não listadas).
- `swift build --scratch-path ~/.versailles-build/racine --jobs 2 --target VersaillesProviders -Xswiftc -warnings-as-errors` → passou sem avisos.
- `swift test --scratch-path ~/.versailles-build/racine --jobs 2 --filter 'Generator' -Xswiftc -warnings-as-errors` → 36 testes em 4 suítes passaram (33 executados, 3 ao vivo pulados em `LiveGenerators`; 32 testes dos geradores do Racine + `fakeGeneratorStreamsEventsAndRecordsRequest`).
- `swift test --scratch-path ~/.versailles-build/racine --jobs 2 --filter 'SSEParser' -Xswiftc -warnings-as-errors` → 6/6 passaram.

## Pedidos de contrato

1. **Tool calls em `Contracts/Generation.swift` (para v2, se desejado)**
   - O contrato congelado v1 declara que o planejador usa linhas canônicas sem tool calling e define apenas `.textDelta(String)` e `.finished(GenerationUsage)` em `GenerationEvent`.
   - O briefing da Fase 1b pediu suporte a tool calls em pedaços no `OpenAICompatibleGenerator`.
   - Proposta opcional para a v2 (se o time decidir adotar tool calling nativo): promover `ToolDefinition`, `ToolChoice`, `ToolCallDelta` e `ToolCall` de `Generators/GeneratorToolCalls.swift` para `Contracts/Generation.swift`, ou manter o adaptador local `generateRich(_:)` fora do protocolo `GeneratorProvider`.
2. **`EnvironmentSecretStore` em `Sources/VersaillesPlatform/SecretsAndHardware.swift`**
   - Atualmente o mapa contém apenas `provider.jev.apiKey` → `TYPESAFE_API_KEY`, `provider.gemini.apiKey` → `GEMINI_API_KEY` e `provider.openrouter.apiKey` → `OPENROUTER_API_KEY`.
   - Proposta: adicionar `provider.openai.apiKey` → `OPENAI_API_KEY` e `provider.anthropic.apiKey` → `ANTHROPIC_API_KEY` para que os geradores OpenAI e Anthropic também possam ser configurados via `EnvironmentSecretStore` em desenvolvimento/CI.

## O que depende do Gabriel

- Nada bloqueia a entrega da Fase 1b dos geradores (tudo compila e passa offline com transporte fake).
- Para rodar o teste ao vivo opcional (`LiveGeneratorTests`), basta executar `VERSAILLES_LIVE=1 swift test ...` em um shell com as chaves exportadas a partir de `~/.config/versailles/keys.env` (e opcionalmente `VERSAILLES_LIVE_OPENROUTER_MODEL`, `VERSAILLES_LIVE_GEMINI_MODEL`, `VERSAILLES_LIVE_ANTHROPIC_MODEL`).
- Decisão de produto opcional: confirmar se `GeneratorProvider` continua sem tool calling na v1 (linhas canônicas) ou se os tipos de `generateRich` devem subir para `Contracts/Generation.swift` na v2.
