# Versailles no Linux

Dois ambientes: Ubuntu 26.04 com o GNOME dele (GNOME Shell 50) e Omarchy 4 (Arch, Hyprland 0.57 ou mais novo, Quickshell). Os dois em Wayland. O app é o mesmo núcleo do Mac e do Windows com outro adaptador.

## As partes

| Parte | Onde | O que faz |
|---|---|---|
| App em Swift | `Sources/VersaillesLinux`, `Sources/VersaillesLinuxApp` | Tudo o que decide: sessão, trava de segurança, voz, Ajustes |
| Janela de Ajustes | `Resources/linux/settings.js` | Desenha as páginas que o app descreve. É outro processo, só enquanto está aberta |
| No GNOME, a extensão | `Resources/linux/versailles@versailles.dev` | O que o Wayland só deixa ao shell: janelas, mouse, teclas, foto da tela, atalho, pílula, barra e perguntas |
| No Hyprland, o próprio app | `HyprlandShell.swift`, `Hyprland.swift`, `CWinNative/linux/hyprland.c` | O mesmo, pelo socket do Hyprland e pelos protocolos Wayland que ele abre a qualquer programa |
| No Hyprland, o que aparece | `Resources/linux/overlay.js` | Pílula, perguntas, resposta, barra, marcas e ícone da bandeja. Outro processo, que só desenha e conta o que a pessoa fez |

`DesktopShell` é o que o resto do app chama. Ele escolhe o ambiente uma vez, por `HYPRLAND_INSTANCE_SIGNATURE`, e fala com um `ShellBackend`: `GnomeExtension` ou `HyprlandShell`. Os métodos e os argumentos são os mesmos nos dois.

A leitura da tela é por AT-SPI, o barramento dos leitores de tela, falado direto pelo D-Bus (`AccessibilityBus`).

## O que é dividido com o Windows

`sharedWithWindows`, no `Package.swift`, lista os arquivos de `Sources/VersaillesWindows` que não têm nada de Windows além do nome. `LinuxSharedNames.swift` dá aos tipos daqui os nomes que eles usam. O alvo `CWinNative`, no Linux, traz as mesmas funções em C feitas com PulseAudio, SQLite e GLib (`Sources/CWinNative/linux`). Os testes desses arquivos rodam nos dois sistemas.

## Segurança

Vale nos dois ambientes, salvo onde se diz o nome de um. O que é só do Hyprland está na seção dele.

- No GNOME, a extensão só atende programas de `/usr/lib/versailles`, conferidos pelo processo de quem chama (`/proc/<pid>/exe`). Limite conhecido: um programa da mesma pessoa que injete código nesse processo passa por ele.
- O que se faz na barra e nas perguntas é dito só ao app, nunca a todo o barramento.
- Um clique do próprio agente nunca responde a uma pergunta: a extensão ignora nos botões dela o que ela mesma injetou, e o mouse do agente passa por baixo da pílula.
- Nada é clicado, digitado ou fotografado enquanto o sistema pede uma senha. Isso vale também para o que passa por fora da extensão, pelo AT-SPI: `ShellState.whenFree` recusa antes.
- O teclado e o mouse da pessoa só são escutados enquanto há um pedido em andamento (`LinuxInputDriver.setWorking`), e só chegam ao app como "tecla", "clique" ou "Esc", nunca qual tecla.
- A foto é tirada fora da visão geral, onde as janelas aparecem pequenas e a tarja das senhas cairia no lugar errado.
- O Chrome só monta a árvore da página quando alguém pede os atributos de uma janela (`GetAttributes`). Sem isso, um campo de senha não seria conhecido nem coberto. `AccessibilityBus.wake` faz esse pedido em todo caminho que olha uma janela.
- O Chrome conta as posições a partir da sombra da janela; a maioria, da borda. `ShellWindow.place` descobre pelo tamanho que o programa informa. Sem isso, a tarja das senhas e os cliques saem deslocados quando a janela não está maximizada.
- O GTK 4 esquece o recheio das caixas em volta quando diz onde um elemento está. A tarja vai do lugar informado até o verdadeiro, calculado pela sobra de cada caixa (`AccessibilityBus.cover`); às vezes cobre mais que o campo. Limite conhecido: recheio bem maior de um lado que do outro. O contorno do que vai ser clicado usa o lugar informado: numa lista do gerenciador de arquivos fica até uns 30 pontos acima e à esquerda. O `GetAccessibleAtPoint` do GTK faz a mesma conta e não serve de prova.
- Com a tela bloqueada a extensão sai, o app fecha o microfone, desiste da pergunta que esperava resposta e esquece a conversa. Os dois se encontram de novo no desbloqueio.

## Hyprland e Omarchy

**Por que não há um serviço no barramento.** No GNOME, `dev.versailles.Shell` existe porque só a extensão pode agir. O Hyprland deixa o próprio app agir, e um serviço seria uma porta a mais: outro programa poderia tomar o nome antes e responder “sim” às perguntas. Aqui o app fala direto com o Hyprland, e com o processo que desenha só por dois pipes, que ninguém mais alcança.

| O quê | Como |
|---|---|
| Janelas, telas, foco, tela cheia, abrir e fechar | Socket do `hyprctl`. Tudo o que descreve a tela vem numa pergunta só (`Hyprland.everything`), do mesmo instante. As ordens são em Lua (`hl.dsp`) |
| Foto | `ext-image-copy-capture`, só da tela pedida, sem virar arquivo. O `wlr-screencopy` do Hyprland guarda o tamanho antigo quando a tela gira |
| Mouse | `zwlr_virtual_pointer_v1` |
| Teclas e texto | `zwp_virtual_keyboard_v1`, com um teclado igual ao da pessoa. As letras que ele não tem (`€`, `ç` num teclado americano) vão por um segundo teclado, feito na hora |
| Copiar | `ext-data-control-v1` |
| Atalho | Um bind posto na configuração enquanto o app roda, que chama `hyprland-global-shortcuts-v1`. Ao recarregar a configuração, ele é posto de novo. Se as teclas já são de outro, vale o próximo atalho de fábrica |
| Bloqueio | `hyprland-lock-notify-v1` |
| Interface | Superfícies do `wlr-layer-shell`, com GTK 4 e `gtk4-layer-shell` |

**Textos longos.** O Hyprland guarda o que um programa ainda não leu e, ao passar de 1 MB (umas 10 mil letras), fecha o programa, com o que a pessoa tinha nele. Por isso só vai mais texto quando a fila do programa, que o kernel conta, está quase vazia.

**Quem apertou.** Durante um pedido, um trecho de Lua avisa que houve uma tecla, um clique ou o Esc, sem dizer qual, e só a este processo. O Hyprland responde em ordem: o que o app aperta é avisado antes do fim da própria chamada, e por isso é descontado sem depender de relógio nem do nome do aparelho. Parado, nada escuta.

**Um clique do agente não responde a uma pergunta.** São três travas:

1. Antes de usar o mouse, o app pede ao overlay que deixe tudo passar, e só segue com a resposta. Sem ela, não clica.
2. O mouse chega ao lugar por um passo ao lado. O Hyprland só olha de novo o que está embaixo quando o mouse se move: com ele já parado sobre “Confirmar”, um clique no mesmo ponto aprovava a pergunta, mesmo com a passagem aberta.
3. Os botões não contam nenhum clique até o app soltar o mouse.

O overlay também fica fora do barramento de acessibilidade, por onde o app lê e aperta.

**A foto sem a pílula.** O overlay some antes da foto e volta depois, o que pisca por alguns quadros. Ele desenha sem a placa de vídeo (`GSK_RENDERER=cairo`), senão a troca chegaria à tela depois da resposta. E some com a menor opacidade que o GTK guarda, não com zero: sem nada para desenhar, o GTK pula o quadro e a pílula ficaria na foto.

**Senha do sistema.** Nada é feito com a tela bloqueada, com o `polkit` do Omarchy aberto ou com a janela de um pedido de senha (chaveiro, `pinentry`, outros agentes do `polkit`). Com um menu ou outra superfície segurando o teclado, nada é clicado nem digitado.

**O que muda para a pessoa.**

- Minimizar leva a janela para onde o dock do Omarchy a guarda (`special:minimized`), e abrir o programa a traz de volta.
- “Metade da tela” move a janela no mosaico; flutuando, ela fica com metade da tela.
- “Mostrar a área de trabalho” vai para um espaço vazio.
- Uma linha nova num texto digitado vai com Shift+Enter, para não enviar uma mensagem pela metade. Num terminal vai Enter.
- O tema “do sistema” usa as cores do tema atual do Omarchy.
- “Abrir no sistema”, no microfone, abre o painel de som do Omarchy.

**Quem é a janela.** O Hyprland só dá a classe. `DesktopEntries.entry(ofWindow:)` acha o programa pelo `StartupWMClass` ou pelo nome do arquivo. Um programa de terminal aberto com nome próprio (`org.omarchy.btop`) é um terminal para a trava, pelo processo; um site aberto como app sem arquivo é o navegador dele.

**Navegadores.** Eles montam a árvore da página quando a acessibilidade já está ligada ao abrirem. O app a liga ao começar e a mantém ligada enquanto está aberto: a partir do `at-spi2-core` 2.62, o sistema a desliga quando sai o último programa que já escutou. Um navegador aberto com ela desligada precisa ser fechado e aberto de novo.

### Testar sem uma tela

O Hyprland 0.57 roda sem tela com um dispositivo DRM que aceite alocar memória, e `hyprctl output create headless` cria a tela. Sem nenhum teclado no computador, a primeira tecla se perde: mantenha um teclado virtual aberto. `VERSAILLES_RESOURCES=Resources/linux` diz ao app onde estão o `settings.js` e o `overlay.js`.

## O que cada programa conta de um jeito

- **Escala da tela.** O shell trabalha em pontos. O Chrome diz em pixels os lugares da página, e em pontos o resto da janela; os programas de X11 dizem tudo em pixels; o Firefox diz em pontos, mas quer em pixels o ponto que se pergunta a ele (`GetAccessibleAtPoint`). `WindowLayout` e `AccessibilityBus.scale(ofPage:in:)` cuidam disso. Errar aqui põe a tarja da senha no lugar errado.
- **Listas do GTK 3 e planilhas do LibreOffice** não entregam as linhas como filhos: são tabelas a que se pergunta por ponto ou por linha e coluna (`cellsShown`). Só entra na leitura o que aparece.
- **Busca de senhas.** `Collection.GetMatches` só é usado no Firefox e nos Chromium. No LibreOffice ele anda por todas as células possíveis e trava o programa; nos outros a árvore é percorrida.
- **Células** são clicadas com o mouse. Selecionada pelo AT-SPI, a célula fica só marcada, e o texto seguinte iria para a célula onde o cursor estava. O LibreOffice também cria outro objeto para a mesma célula a cada pergunta, por isso ela é reconhecida pelo lugar na tabela.
- **Documento do Writer** é um campo só, com o texto dos parágrafos que aparecem. No AT-SPI cada parágrafo tem o foco sozinho, e cada Enter cria outro.
- **Tocador de vídeo do Chrome** (`<video controls>`) responde “vídeo” no lugar de cada um dos seus controles, e a barra guarda um tempo velho enquanto o vídeo toca. A regra é a do Mac, no mesmo arquivo (`SettledHitTest`): nesse tocador a barra conta como descoberta, e um passo para a frente e outro para trás, com as ações do próprio Chrome, dizem onde o vídeo está antes de pular.
- **Menus fechados** têm a árvore inteira montada em programas grandes; a leitura para no estado do que não aparece.

## Voz

- **O modelo** (Parakeet, pelo sherpa-onnx) é um só para o app inteiro e sai da memória 5 min depois do último uso. Fica enquanto “Manter a voz sempre pronta” ou “Acionar pela voz” está ligado (cerca de 1 GB). A sessão que o usa é a do Mac, `ParakeetSpeechSession`.
- **Uma thread.** Com mais, o motor gira meio segundo depois de cada leitura: quatro gastavam 4,9 s de processador para ler 3 s de som, e uma gasta 0,18 s.
- **O idioma.** O modelo descobre o idioma pelo som, e uma frase curta não basta: “para” saía “But”, e o nome, “Версай”. `ParakeetOpening` põe antes do som algumas palavras do eSpeak no idioma da pessoa e tira do texto o que veio delas.
- **Voz das respostas.** Sem nada baixado, fala o eSpeak NG do Ubuntu. Com a “Voz natural” dos Ajustes, falam duas vozes do Piper (Cadu em português, Norman em inglês), uma frase por vez, em uns 0,25 s cada (`LinuxAnswerVoice`). O eSpeak só escreve como as palavras soam, como programa à parte, porque a licença dele é GPL. Quem faz o som é o ONNX Runtime que já vem com o motor da escuta, chamado direto (`piper.c`).
- **Por que não o Piper do sherpa-onnx.** Ele corta o primeiro som de cada frase (“Versalhes” saía “Era Salles”), porque esquece a pausa depois da marca de começo. E os dados de pronúncia do eSpeak do Ubuntu são mais velhos que os do treino: com eles o reconhecedor errava 28 palavras em 276, e com os do pacote `piper-tts` erra 6. Por isso o download traz esses dados.
- **Chamar pelo nome.** `NameListening` é o `WakeListener` do Mac com o microfone daqui. Parado, só mede o volume (1% de um núcleo); o modelo só lê quando alguém fala. Fecha com a tela bloqueada e nunca usa um reconhecedor de fora.
- **Palavras em dúvida.** Uma frase curta dita logo depois de uma resposta, que não é pedido nem conversa com quem está perto, vai ao modelo com o que foi dito e respondido antes (`RecentConversation.mayGoOn`), sem imagem. O modelo diz se é para o assistente; se disser que não, fica em silêncio, como no Mac (`Transcript.goesOn = .perhaps`). Só com um modelo de texto em uso, e nunca palavras da caixa de som.
- **O nome pelo som.** `SoundOfTheName` faz em C as contas da rede do Mac (`docs/pesquisa/som-do-nome.md`), com os mesmos pesos e limites. Com cinco vozes naturais, 192 de 234 chamadas foram ouvidas; só pelo texto eram 118. Enquanto algo toca, uma chamada só pelo som precisa da prova de que foi uma pessoa.
- **O som do próprio computador.** Enquanto algo toca numa caixa de som, `audio.c` ouve também a saída padrão, e `PlayedSound` tira esse som do microfone. Um aviso do servidor de som diz quando começa e quando para; com fone ou em silêncio, nada é aberto. As contas são as do Mac: `EchoCanceller`, `CleanSpeech`, `VoiceEvidence`, `PlayedSilence` e `NearbyVoice` compilam aqui sem mudança, sobre um módulo `Accelerate` nosso com as poucas funções que eles chamam.
- **Quem falou.** Primeiro pelo som, como no Mac. Sem certeza, o mesmo modelo lê o que tocou, e `PlayedWords` compara as palavras e o ritmo. Mais rígido que no Mac: o ritmo conta também quando não se leu nada do que tocou. O que veio da caixa de som é ignorado; o que ficou em dúvida segue a regra de quando há som tocando.
- **Um microfone só.** `RoomMicrophone` abre o microfone uma vez para todos que escutam. Cada abertura alinha de um jeito o microfone com o que toca, e o filme vazava 1 a 2 s depois de cada chamada.
- **O que vem antes da voz** não é lido (`ParakeetOpening.beforeTheVoice`): numa conversa aberta eram até 13 s de resto de filme junto com o pedido.
- **Sem segunda leitura.** O `SecondReader` do Mac relê com o modelo escolhido o que o reconhecedor da Apple escreveu. Aqui é o próprio modelo que ouve desde o nome.
- **Durante um pedido** feito pela voz, `StopOnlyListener` escuta só o que o interrompe e a resposta de uma pergunta.

## Ajustes

As nove seções são as do Windows, num processo à parte (`settings.js`). O que é do Linux:

- **“Acionar pela voz”.** A chave, as frases e a sensibilidade. Com um modelo deste computador em uso, “Testar a voz” liga o teste: mostra o microfone, as palavras e o nome enquanto a pessoa fala, e nada é executado (`WakeVoiceTest`, `NameListening.setTesting`). Ao fechar a janela ou depois de um minuto, o teste acaba. Sem o dicionário ortográfico do sistema não há sugestão de contar uma forma escrita errada do nome como outra chave.
- **“Usar só o modo local, sem internet”.** Os provedores de decisão e de texto saem da sessão; os de voz continuam (são escolhidos à parte). Os provedores continuam guardados no arquivo para quando a chave for desligada. Com um provedor de decisão configurado, o pedido que precisa de um modelo responde que o modo local só faz comandos simples; sem nenhum, responde que falta a chave de decisão.
- **A lista de provedores.** Todos os provedores salvos aparecem agrupados em Decisão, Texto e Voz (`ProvidersConfiguration.groupedForUI()`), com o primeiro ligado de cada grupo como principal e os outros como reservas; os botões ligam e desligam, sobem e descem dentro do grupo (`ProvidersConfiguration.move(providerID:toIndex:)`, que reescreve as prioridades lidas pelo `GeneratorFallback`) e escolhem qual deles os campos editam. “Adicionar” cria uma reserva nova no fim do grupo, com id e nome de chave próprios (`addQuebraGalho`, `addOpenAICompatible`, `addChatGPTSubscription`, … do runtime).
- **A conta do ChatGPT.** O provedor “ChatGPT (assinatura)” usa o plano da pessoa em vez de uma chave de API. “Entrar com ChatGPT” abre o navegador e espera o retorno numa porta livre de 127.0.0.1 (`/auth/callback`); state, nonce e o PKCE S256 são gerados aqui, a assinatura RS256 do ID token é conferida no próprio app (SHA-256 e RSA em Swift, sem Security.framework/CNG) e a sessão fica no chaveiro do sistema sob `provider.chatgpt.session`. Uma tentativa que não volta em 5 minutos é encerrada; “Sair” apaga a sessão local e avisa se o ChatGPT não confirmou o encerramento. O slot da sessão nunca recebe uma chave de API digitada.

## Protocolo da extensão

Nome `dev.versailles.Shell`, objeto `/dev/versailles/Shell`. `Call(método, argumentos em JSON)` devolve JSON; `Picture(arquivo, cursor)` escreve um PNG no arquivo recebido; o sinal `Event(tipo, detalhes em JSON)` vai só para quem chamou `Watch` ou `Attach`. Os métodos estão em `METHODS`, no `extension.js`.

## Testar o GNOME sem uma tela

```sh
gnome-shell --headless --wayland-display versailles-0 --virtual-monitor 1600x900
```

Com `VERSAILLES_SHELL_TRUSTS=<pasta da compilação>/` (a barra no fim conta) no ambiente do shell, a extensão atende a compilação local. `VERSAILLES_RESOURCES=Resources/linux` diz ao app onde está o `settings.js`.

Um teste do `VersaillesRuntimeTests` que grava um ajuste e o lê em seguida pode falhar ao acaso, cada vez um. É um defeito do Foundation no Linux: com muitos `UserDefaults(suiteName:)` criados ao mesmo tempo, 2 a 3% das gravações se perdem. O app usa um só e não perdeu nenhuma em 40 mil. Sozinho, o teste passa.

## O que ainda falta

- Provar quem falou em toda frase curta dita por cima de um filme com falas: algumas ficam em dúvida e são ignoradas na conversa aberta. Chamar pelo nome resolve. Tudo isso foi medido numa sala simulada, não com caixa de som e microfone de verdade.
- O login real da conta do ChatGPT (`auth.openai.com` com o retorno de um navegador de verdade em 127.0.0.1) ainda não rodou: os testes cobrem o listener, o PKCE, o RS256 com vetor do OpenSSL e o transporte falso. Falta Eduardo tentar “Entrar com ChatGPT” uma vez no Windows e uma vez no Linux.
- O que o Mac tem e aqui ainda não, no Windows também:
  - segurar o atalho para falar, com os pedidos feitos enquanto a pessoa ainda fala, e segurá-lo para responder a uma pergunta;
  - “Reduzir ruído”, que no Mac é o processamento de voz do sistema, sem equivalente aqui; atualizações e “Relatar um problema”, que dependem de uma versão publicada.
- No Hyprland:
  - provar numa máquina com Omarchy de verdade. Tudo foi medido no Hyprland 0.57.2 do Arch, sem tela e sem placa de vídeo, com as partes do Omarchy que importam imitadas;
  - configuração no formato antigo (`hyprland.conf`), que o 0.57 deixou de aceitar pelo socket;
  - com `ecosystem:enforce_permissions` ligado, o Hyprland pergunta antes da primeira foto.
- Outras versões do GNOME, KDE e outras distribuições.
