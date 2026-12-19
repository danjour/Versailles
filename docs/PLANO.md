# Versailles: plano do orquestrador (versão de 19/12/2026)

## Objetivo
Um agente de computer use em tempo real, de código aberto, inspirado no Skydive. Você fala ou digita, ele vê a tela, age e pode ser interrompido a qualquer momento.
Começa no macOS. Windows e Linux vêm depois.

## Decisões tomadas (Gabriel, 18 e 19/12/2026)
- **Linguagem:** 100% Swift (Swift 6), com um núcleo portátil e adaptadores por plataforma.
- **Licença:** Apache 2.0.
- **Repositório:** github.com/graseeel/Versailles, público.
- **BYOK:** o usuário põe as próprias chaves e escolhe os modelos. Nada fica preso a uma configuração nossa.
- **Modelos de decisão:** aceleradores opcionais, no caminho do Benson.
  - Filtram a conversa que não é com o agente.
  - Detectam injeção de prompt.
  - Miram e escolhem o elemento certo na tela.
  - Confirmam o passo e acionam o portão de segurança.
- **Roteamento por capacidade:** cada provedor declara o que sabe fazer (`noul`, `choice`, `score`, `box`, entrada de áudio, imagem ou vídeo, geração de texto, voz em tempo real). O app usa o que estiver configurado e degrada com elegância quando falta algo.
- **Onboarding de voz no estilo do Soto:** detecta o hardware e indica o modelo local de transcrição adequado (por exemplo, Parakeet Ultra no Apple Neural Engine), ou deixa usar uma chave de API. Os modelos de decisão não entram nesse esquema.
- **Transcrição padrão sem chave:**
  - No macOS 26 ou mais novo, o Apple Speech (SpeechAnalyzer): sem chave de API, sem servidor e sem download.
  - O Parakeet Ultra entra como opção local de maior qualidade.
  - (Nota Backlog do Gabriel.)
- **Animação de acionamento:** inspirada na da Siri no iPadOS 27. Ver `docs/design/animacao-acionamento.md`.
- **Voz de saída:** o Versailles também fala, como o modo voz do ChatGPT e do Gemini. O formato vai ser definido na Fase 0 (ver Perrault).

## Arquitetura (alvos do SwiftPM)
| Alvo | Portátil? | Conteúdo |
|---|---|---|
| `VersaillesCore` | sim | ciclo do agente (ouvir, ver, decidir, agir, verificar), estado da sessão, diário de ações e undo, política de segurança |
| `VersaillesProviders` | sim | protocolos `DecisionProvider`, `GeneratorProvider`, `SpeechToTextProvider` e `TextToSpeechProvider`, mais o registro de capacidades. Implementações: Gemini Decision, Jev (TypeSafe), OpenRouter Decisions, geradores compatíveis com OpenAI, Anthropic e Gemini |
| `VersaillesPlatform` | sim (só protocolos) | `ScreenSource`, `AccessibilityReader`, `InputDriver`, `AudioInput`, `AudioOutput`, `Overlay`, `SecretStore`, `HardwareProfile` |
| `VersaillesMac` | não | ScreenCaptureKit, AX, CGEvent, AVAudioEngine, CoreML, Keychain, AppKit |
| `VersaillesApp` | não | app de barra de menus em SwiftUI e AppKit, onboarding e HUD |
| `versailles-mcp` | sim | servidor MCP para o Codex e o Claude Code (Fase 3) |

Regra: os alvos portáteis nunca importam frameworks da Apple. O CI compila os alvos portáteis no Linux desde o primeiro dia.
Depois virão `VersaillesWindows` (WGC, UI Automation, SendInput, WASAPI, Credential Manager) e `VersaillesLinux` (portal do PipeWire, AT-SPI, libei, Secret Service).

## Time (nomes da corte de Versalhes)
| Agente | Função | CLI e modelo | Máquina | Fase |
|---|---|---|---|---|
| Mansart | Integrador, o único que mexe no git: estrutura do projeto, build, assinatura, CI | qg gpt-6-luna-free | imac | 0 |
| Perrault | Batedor: estudo do Benson e do Freefall, plataformas, voz, onboarding | qg muse-ember-1.1 | imac2 | 0 |
| Colbert | Motor de decisão: Jev + Gemini D2, benchmark, limiares, custo e latência | qg gpt-6-luna-free | macmini | 0 |
| Le Brun | Visual: HUD, overlays, barra de menus, onboarding | Codex GPT Astra 6.3 | imac | 1 |
| Lully | Voz: entrada (VAD, STT, fim de turno) e saída (TTS e tempo real) | qg gpt-6-luna-free | imac | 1 |
| Le Nôtre | Olhos: ScreenCaptureKit, diff de tela, árvore AX, OCR | Devin swe-2-1-xhigh | macmini | 1 |
| Bontemps | Mãos: injeção de input, ações AX, undo, kill switch | Agy Gemini Helium | macmini | 1 |
| Vauban | Segurança: SafetyGate, confirmações, injeção de prompt, privacidade | Devin swe-2-1-max | imac2 | 1 |
| Saint-Simon | Revisor independente (não edita) | Pi muse-ember-1.1 | imac2 | 0+ |

## Fases
- **Fase 0, fundação:**
  - Mansart: repositório, licença, esqueleto do SwiftPM e CI.
  - Perrault: estudos que embasam as decisões.
  - Colbert: benchmark Jev × Gemini Decision 2 com capturas reais.
- **Fase 1:** os módulos em paralelo, cada um no seu alvo, sem arquivos em comum.
- **Fase 2:** o ciclo em tempo real integrado. Meta: reação abaixo de 1 s e interrupção por voz, mouse ou Esc.
- **Fase 3:** MCP, modos Padrão e Rápido, e avaliação com tarefas no estilo OSWorld.

Toda entrega passa pelo Saint-Simon e depois pela validação do orquestrador contra o critério de aceite.
