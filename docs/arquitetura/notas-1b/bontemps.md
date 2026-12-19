# Notas da Fase 1b — Bontemps (Mãos, Execução e Diário)

**Data:** 19/12/2026 · **Agente:** Bontemps · **Máquina:** `imac` (macOS 27.3, `arm64`, Swift 6.4)

## Resumo das entregas

1. **`tools/VersaillesTestHost/install.sh`**
   - Build alterado para `--scratch-path "${HOME}/.versailles-build/testhost" --jobs 2`, sem criar `.build/` dentro do repositório.
   - Allowlist (`~/.config/versailles/testhost-allow.txt`) agora inclui de forma idempotente o caminho absoluto de `~/.versailles-build/` (com `/` final, liberando a subárvore de builds fora do repositório), preservando edições existentes.
   - Reinstalado e validado no `imac`: `versailles-testhost status` respondeu em `launchctl manager: Aqua` com a mesma assinatura (`sha1=00d7d5c53c125ccd4b4c3ec7ec43fa60e386907c`).

2. **`Sources/VersaillesRuntime/Execution/` (portátil)**
   - Movido para `VersaillesRuntime` conforme decisão do orquestrador (`msg_b3daa114a14b`), usando diretamente `InputDriver`, `ApplicationController` e `AccessibilityReader` de `VersaillesPlatform`, sem protocolos espelhados no `VersaillesCore`.
   - `ActionExecutor`:
     - Resolve `ActionTarget` (`.element`, `.point`, `.focused`).
     - Para clique primário simples (`left`, `count == 1`), prefere a ação de acessibilidade configurada (`AXPress` por padrão) quando o elemento declara suporte; cai para clique no centro de `element.frame` quando o elemento não oferece a ação ou recusa a execução (exceto em `elementNotFound` ou cancelamento).
     - Cliques com botão direito/meio ou `count > 1` vão direto para coordenadas.
     - `drag` envia `mouseUp` de melhor esforço em caso de falha ou cancelamento após `mouseDown`, evitando deixar o botão pressionado.
     - `typeText` com alvo foca via AX e cai para clique em coordenadas se `focus` falhar (erro não cancelado).
     - `setValue` captura o `value` anterior (melhor esforço) em `ActionExecutionResult.previousValue` para desfazer via diário.
     - `wait` coopera com cancelamento em fatias configuráveis (`waitSliceDuration`, padrão `25 ms`).
     - Cancelamento cooperativo imediato via cancelamento de `Task` ou `userActivity` (`mouseMoved`, `mouseClicked`, `keyPressed` ou `Esc × 2` em `1 s`).
     - Publica `stepProposed`, `interrupted` e `stepFinished` no `EventBus` quando informado.
     - Não consulta o `SafetyGate` (composição da Fase 2).
   - `ExecutionInterruptDetector` e `DoubleEscapeTracker`: tipos portáveis puros para conversão de `UserInputEvent` em `InterruptSource`.
   - Extensão `ActionJournal.record(_ result: ActionExecutionResult)` vivendo em `VersaillesRuntime` para não acoplar o `VersaillesCore` ao executor.

3. **`Sources/VersaillesCore/Journal/` (portátil)**
   - `ActionJournal` (ator com buffer em memória limitado por `maxEntries`, padrão `500`).
   - `UndoStrategy`:
     - `.setValue` com `previousValue` capturado → `.restoreValue(elementID, previousValue:)` (gera `.setValue` reverso).
     - `.typeText` não vazio → `.pressUndoShortcut(cmd+z)`.
     - Todas as demais ações, bem como ações que não obtiveram `.success` ou `setValue` sem valor anterior, ficam marcadas como `.none(reason:)`.
   - `JournalEntry.redactedLine` e `redactedSummary` passam por `Redactor.redact` para não vazar segredos evidentes (ex.: `Bearer ...`).

4. **`Sources/VersaillesMac/Input/`**
   - `CGEventInputDriver: InputDriver`:
     - Injeta `moveMouse`, `mouseDown`, `mouseUp`, `click` (com `mouseEventClickState` incremental), `scroll` (unidades em pixels, `wheel1 = dy`, `wheel2 = dx`, clamp seguro para `Int32`), `press` (flags explícitas) e `typeText` (fatias UTF-16 de até 20 unidades sem quebrar pares substitutos/emojis).
     - Usa `CGEventSource(stateID: .privateState)` e marca cada evento sintético em `eventSourceUserData` com a tag `0x5645_5253_0000_0001` (`"VERS"` + versão 1), evitando colisão com o Freefall.
     - Se `CGPreflightPostEventAccess()` for falso, lança `VersaillesError.permissionDenied(.accessibility)`.
     - `userActivity` retorna um stream independente por assinante (`UserActivityHub`), iniciando um `CGEventTap` `.listenOnly` sob demanda no primeiro assinante e parando ao encerrar o último. Filtra eventos com `agentTag` e ignora auto-repeat de `Esc`. Reabilita o tap automaticamente em `.tapDisabledByTimeout` / `.tapDisabledByUserInput`. Se Monitoramento de Entrada faltar ou não houver sessão Aqua, registra `lastMonitoringError = .permissionDenied(.inputMonitoring)`.
   - `KeyCodeMapping.swift`: mapeamento ANSI completo para todos os casos de `KeyName`, `Modifier` e `MouseButton`, mais `UnicodeTypingChunker` e `CGUserInputClassifier` (testáveis sem TCC).

5. **`Sources/VersaillesMac/Apps/`**
   - `WorkspaceApplicationController: ApplicationController` com `NSWorkspace`:
     - `open(application:)`: resolve por caminho `.app`/absoluto, bundle ID (`urlForApplication(withBundleIdentifier:)`), app já em execução ou busca em `/Applications`, `/System/Applications`, `/System/Applications/Utilities` e `~/Applications` (sem usar a API obsoleta `fullPath(forApplication:)`).
     - `open(url:)`: valida presença de `scheme` e abre no handler padrão.
     - `activate(_:)`: resolve por PID, bundle ID ou nome entre apps não encerrados e chama `activate()`.
     - `runningApplications()`: lista apps com `activationPolicy == .regular`, ordenados de forma determinística por nome e PID.

6. **Fakes e testes**
   - `Sources/VersaillesTestSupport/Fakes/Execution/ScriptedExecutionFakes.swift`: `ScriptedAccessibilityReader` e `ScriptedInputDriver` para injetar falhas controladas em `perform`/`focus`/`setValue` e no meio de `drag`.
   - `Tests/VersaillesRuntimeTests/Execution/ActionExecutorTests.swift`: 18 testes.
   - `Tests/VersaillesCoreTests/Journal/ActionJournalTests.swift`: 9 testes.
   - `Tests/VersaillesMacTests/Input/CGEventInputDriverTests.swift`: 8 testes sem TCC + 1 teste com `.tags(.requiresTCC)` e `.enabled(if: CGPreflightListenEventAccess())`.
   - `Tests/VersaillesMacTests/Apps/WorkspaceApplicationControllerTests.swift`: 6 testes.

## Resultado de build e testes

- `scripts/check-portable.sh`: **PASS** (e conferido manualmente que `Sources/VersaillesRuntime/` importa apenas `Foundation`, `VersaillesCore` e `VersaillesPlatform`).
- Build com `-Xswiftc -warnings-as-errors --jobs 2 --scratch-path ~/.versailles-build/bontemps`:
  - `VersaillesCore`: **0 erros, 0 avisos**
  - `VersaillesRuntime`: **0 erros, 0 avisos**
  - `VersaillesMac`: **0 erros, 0 avisos**
- Testes (`swift test --scratch-path ~/.versailles-build/bontemps --jobs 2 --filter 'ActionExecutor|ActionJournal|CGEventInputDriver|WorkspaceApplicationController'`):
  - **41 passando, 1 pulado (`.requiresTCC`), 0 falhando** (42 no total).
  - Pulado: `eventTapStartsAndStopsWhenInputMonitoringGranted` (aguarda permissão de Monitoramento de Entrada via `VersaillesTestHost`).

## Pedidos de contrato

1. **Alvo `VersaillesRuntime` (já decidido pelo orquestrador):**
   - `Package.swift` (aplicado apenas na cópia local de trabalho; **não** entregue): adicionar `VersaillesRuntime` (deps: `VersaillesCore`, `VersaillesPlatform`, `VersaillesProviders`) e `VersaillesRuntimeTests` (deps: `VersaillesRuntime`, `VersaillesTestSupport`).
   - `scripts/check-portable.sh`: incluir `Sources/VersaillesRuntime` na lista `TARGETS` para garantir portabilidade no CI.

## Decisões e limites conhecidos

- **Sem `Package.swift` na entrega:** por instrução do orquestrador, `Package.swift` não foi copiado para `~/Developer/Versailles/`. O Le Vau acrescentará o alvo `VersaillesRuntime` / `VersaillesRuntimeTests` na entrega dele.
- **Mapeamento de teclas ANSI:** `CGInputMapping.keyCode(for:)` usa os códigos virtuais ANSI (`kVK_*`). Teclados não-ANSI (ex.: ABNT2) podem ter diferenças pontuais para pontuação; `typeText` via Unicode contorna isso para inserção de texto.
- **`typeText` e `cmd+z`:** o undo via `cmd+z` depende do app de destino aceitar o atalho com o mesmo campo focado; `ActionJournal` registra apenas a estratégia, e a Fase 2 decide quando executá-la.
- **Sessão sem TCC:** `CGEventInputDriver.execute(_:)` foi verificado retornando `VersaillesError.permissionDenied(.accessibility)` quando sem permissão. Testes reais de injeção/tap ficam para rodar pelo `VersaillesTestHost` após concessão das permissões.

## O que depende do Gabriel

1. No `imac`, conceder ao `~/Applications/VersaillesTestHost.app` as permissões de **Acessibilidade**, **Gravação de Tela** e **Monitoramento de Entrada** (conforme `docs/arquitetura/testhost.md`), para liberar o teste `.requiresTCC` e a medição real do `HandsSpike`. *(Atualização pós-revisão: no `imac`, todas as permissões já estão concedidas e validadas.)*
2. Quando o sync estiver pronto no `macmini` e `imac2`, rodar `./tools/VersaillesTestHost/install.sh` em cada máquina (agora já incluindo `~/.versailles-build/` na allowlist e desbloqueando o chaveiro antes de `set-keychain-settings`) e conceder as mesmas 3 permissões.

## Correções da revisão 1b (re-revisão do Dangeau)

| Achado | Severidade | Status | Como foi resolvido |
|---|---|---|---|
| 1. `drag` cancelado sem `mouseUp` | bloqueante | **Corrigido** | `ActionExecutor.performDrag` executa `mouseUp` em `Task.detached(priority: .userInitiated)` fora do cancelamento cooperativo. `CGEventInputDriver.execute(_:)` ignora `Task.checkCancellation()` para `.mouseUp` (helper `shouldCheckCancellation(for:)`). Testes: `dragReleasesMouseButtonOnMidDragCancellationWithCancellationAwareDriver` (executor) e `mouseUpBypassesCancellationCheckWhileOtherPrimitivesCheckCancellation` (driver). |
| 2. Journal vazando texto do usuário | bloqueante | **Corrigido** | `JournalEntry` não armazena mais o `ActionStep` cru nem o `previousValue`; guarda apenas `stepID`, `origin`, `risk` e `redactedLine` sanitizado por `ActionJournal.sanitizedActionLine(for:)` (ex.: `type (23 chars) @e7`, `set-value @e9 (19 chars)`). `UndoStrategy.restoreValue(ElementID)` não carrega o texto anterior; o valor fica só em memória no ator `ActionJournal` embrulhado em `Secret` (não `Codable`, espelho vazio em `dump`/`description`), com teto de `4096` bytes UTF-8 por entrada (acima disso vira `.none`). `typeText` usa `cmd+z` sem guardar texto. `description`/`debugDescription` retornam `redactedSummary`. Teste com as sondas em pt-BR (senha, cartão `4111…`, `previousValue`, CPF e `Bearer`). |
| 3. `Esc×2` perdido entre passos | bloqueante | **Corrigido** | `ActionExecutor` mantém um `InterruptSession` persistente (com `ExecutorInterruptState` ator e `monitorTask` único enquanto o executor vive). Cliques/movimentos/teclas comuns só interrompem quando há passo ativo; `Esc` é sempre acumulado no `DoubleEscapeTracker`, sobrevivendo entre passos consecutivos e no intervalo entre eles. `resetInterruptState()` e `stopMonitoring()` disponíveis; `deinit` encerra o monitor. Testes: `doubleEscapeAcrossConsecutiveStepsInterruptsSecondStep` e `doubleEscapeBetweenStepsInterruptsNextStep`. |
| 4. Undo perdido após efeito aplicado | importante | **Corrigido** | `StepMetadataTracker` (ator) preserva `previousValue` e `effectApplied` em todos os ramos de erro/cancelamento. `ActionExecutionResult` e `JournalEntry` expõem `effectApplied` e `interruptedAfterApply`. Para `setValue`, `effectApplied` é marcado logo após `accessibility.setValue` retornar; para `typeText` não vazio, se o cancelamento ocorrer durante/após `input.execute(.typeText)`. O journal mantém o undo e exibe `"interrupted after apply"` no resumo. Testes no executor (sonda com `setValueDelay` de 120 ms e cancelamento aos 30 ms) e no journal. |
| 5. Journal sem teto de bytes | importante | **Corrigido** | `ActionJournal` mantém `maxEntries` (500) e acrescenta `maxBytes` (1 MB por padrão), descartando entradas mais antigas e liberando seus `undoPayloads` ao ultrapassar qualquer um dos limites. `retainedBytes()` expõe o uso estimado; `maxBytesDropsOldestEntriesAndReleasesUndoPayloads` cobre o descarte. |
| 6. Corrida e self-retain do tap | importante | **Corrigido** | `CGEventInputDriver` substitui o `Unmanaged.passRetained(self)` por um wrapper `TapCallbackContext` com `weak var driver`, retido apenas durante a vida da thread do tap e liberado após `CFMachPortInvalidate`. Máquina de estados `stopped/starting/running/stopping` sob `NSCondition` serializa `startMonitoring()`/`stopMonitoring()` (idempotentes e thread-safe) e `CFRunLoopPerformBlock` + `stopRequested` fecham a corrida entre `ready.signal()` e `CFRunLoopRun()`. Testes: `concurrentStartAndStopMonitoringAreIdempotentAndSafe` e `droppingDriverWhileMonitoringDoesNotLeak` (`.requiresTCC`, passou em Aqua). |
| 7. `activate` por PID sem conferir bundle | importante | **Corrigido** | `ApplicationResolutionHelper.verifyPIDIdentity(expected:actualBundleID:actualName:)` valida o `bundleID` (ou nome, se `bundleID` ausente) antes de ativar um processo encontrado por PID. Em divergência (PID reciclado), `activate(_:)` lança `VersaillesError.invalidInput` em vez de ativar outro app. Testes unitário e ao vivo contra PID em execução. |
| 8. `setup-signing.sh` ordem do chaveiro | importante | **Corrigido** | `unlock-keychain` agora roda antes de `set-keychain-settings` (e falha em `set-keychain-settings` emite aviso sem abortar a instalação já desbloqueada). Validado no `imac` com `security lock-keychain` seguido de `./tools/VersaillesTestHost/install.sh` (PASS, mesma assinatura `sha1=00d7d5c53c125ccd4b4c3ec7ec43fa60e386907c` e 4 permissões TCC preservadas). |
| 9. Menores do relatório (Dangeau 8, 9, 10, 12) | menor | **Parcial / justificado** | **Dangeau #8 (corrigido):** `findElement`/`findFocusedElement` recusam `isEnabled == false` com `TargetResolutionError.elementDisabled` (+ teste). **Dangeau #9 (pendente de integração):** resolução cross-app depende do mapa ID→handle do `AccessibilityReader` do Le Nôtre (`Sources/VersaillesMac/{Screen,Accessibility}/`), a confirmar com teste de integração na Fase 2. **Dangeau #10 (corrigido):** `Allowlist.swift` ignora regra `/`, `AllowlistTests.swift` ganhou os casos de sonda (`..` interno/escapando, prefixo irmão no repo, relativo com/sem `cwd`, diretório, não-executável, regra sem `/` final e `/`), e `docs/arquitetura/testhost.md` documenta a superfície de confiança de `~/.versailles-build/` e o limite de hardlinks. **Dangeau #12 (corrigido):** `install.sh` cria `testhost-allow.txt` com `chmod 600`. |

### Validação pós-correções

- **`./scripts/check-portable.sh`:** **PASS**.
- **Build & testes em Background (`--scratch-path ~/.versailles-build/bontemps --jobs 2 -Xswiftc -warnings-as-errors`, após sincronizar `Sources/VersaillesCore/Model/Actions.swift`):**
  - `ActionExecutor`: **23 passaram, 0 falharam**.
  - `ActionJournal`: **12 passaram, 0 falharam**.
  - `CGEventInputDriver` + `WorkspaceApplicationController`: **18 passaram, 2 pulados (`.requiresTCC`), 0 falharam**.
  - **Total suíte filtrada (Background):** **53 passaram, 2 pulados, 0 falharam**.
- **`tools/VersaillesTestHost` (`--scratch-path ~/.versailles-build/testhost-tests --jobs 2 -Xswiftc -warnings-as-errors`):**
  - `ExecutableAllowlist`: **3 passaram, 0 falharam**.
- **Teste de chaveiro travado (`security lock-keychain` + `./tools/VersaillesTestHost/install.sh`):** **PASS** (mesmo `sha1=00d7d5c53c125ccd4b4c3ec7ec43fa60e386907c`, `Aqua`, todas as 4 permissões `true` e `CGEventTap (.cgSession,listen): true`).
- **`VersaillesMacTests` pela sessão Aqua (`versailles-testhost run -- ...`):**
  - Com `swiftpm-testing-helper --filter 'CGEventInputDriver|WorkspaceApplicationController'`: **19 passaram, 1 pulado (`executeReportsAccessibilityPermissionDeniedWhenUntrusted`, pois Acessibilidade está concedida em Aqua), 0 falharam**. Tanto `eventTapStartsAndStopsWhenInputMonitoringGranted` quanto `droppingDriverWhileMonitoringDoesNotLeak` **passaram** em Aqua.
  - *Observação fora do meu escopo:* ao rodar o bundle `VersaillesMacTests.xctest` inteiro via `xctest` em Aqua, o teste `PCMDecodingTests.decodeAndConvert` (área `Speech`, Lully) encerrou com `SIGTRAP` (`exit 133`) dentro de `AnalyzerInput.data(from:)`. Por isso executei as suítes `CGEventInputDriver|WorkspaceApplicationController` filtradas via `swiftpm-testing-helper` através do `versailles-testhost`.
