# Benchmarks: Windows x Linux

Comparação de desempenho entre o Windows e várias distros Linux no mesmo notebook.
**O Windows é sempre a base (100%)**, e cada distro é comparada com ele, nunca só com outra distro.

A rodada 1 já tem scripts ([como rodar](#como-rodar-a-rodada-1)). A base do Windows está sendo medida em
[`resultados/windows`](resultados/windows); ainda não há resultados de Linux.

**Máquina:** Dell Latitude 5450, Core Ultra 7 165U, GPU integrada Intel `8086:7d45` e NPU `8086:7d1d`.

## Sistemas

| Sistema | Papel | Situação |
|---|---|---|
| Windows já instalado no notebook | Base | Definido |
| `bazzite-image` | Imagem deste repositório | Definido |
| Bazzite DX | Mostra o efeito das nossas mudanças | Proposta |
| Fedora KDE | Mostra o efeito do Bazzite sobre o Fedora | Proposta |
| Ubuntu LTS | Distro mais comum em notebooks certificados | Proposta |
| CachyOS | Distro voltada a desempenho | Proposta |

### Linux em SSD externo

As distros são medidas primeiro em um SSD externo, com o Windows intacto no disco interno. Isso muda alguns testes:

| Testes | O que muda |
|---|---|
| `SSD-1` a `SSD-5` e `SIS-1` | Ficam de fora até a distro estar no disco interno |
| `CPU-4` e `SIS-6` | Entram com aviso, porque também usam o disco |
| `BAT-1` a `BAT-4` e `SIS-3` | São aproximados: o SSD externo gasta bateria e pode atrapalhar a suspensão |
| Os demais | Não dependem do disco e valem normalmente |

Deixe o SSD externo conectado também nos testes de bateria do Windows, sempre na mesma porta.
Use nomes separados para cada fase, como `bazzite-image-externo` e, depois da instalação definitiva, `bazzite-image`.
Assim dá para ver o quanto o disco pesava.

## Lista de testes

A **rodada 1** é o mínimo para comparar um sistema. A **rodada 2** aprofunda o resultado.

### Processador

| ID | Teste | Ferramenta | Medida | Melhor | Rodada |
|---|---|---|---|---|---|
| CPU-1 | Uso geral, um núcleo e vários | Geekbench 7 | pontos | maior | 1 |
| CPU-2 | Compactar e descompactar | 7-Zip (`7z b`) | MIPS | maior | 1 |
| CPU-3 | Renderizar em 3D | Blender Benchmark, CPU | amostras/min | maior | 1 |
| CPU-4 | Compilar um projeto real | Go, [GitHub CLI](https://github.com/cli/cli) | segundos | menor | 1 |
| CPU-5 | Converter vídeo por software | FFmpeg, x264 e SVT-AV1 | quadros/s | maior | 2 |
| CPU-6 | Carga contínua por 20 min | Blender em repetição | % mantida em relação à melhor volta, °C, GHz e watts | maior % | 1 |

- **CPU-4:** os dois sistemas compilam para o mesmo destino (`GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -a`),
  para que o trabalho seja idêntico. As dependências são baixadas antes.
- **CPU-6:** importa muito neste notebook, porque o controle de temperatura e energia
  é diferente em cada sistema (Intel Dynamic Tuning no Windows, `thermald` no Linux, se ativo).
  Frequência e consumo do processador vêm do HWiNFO no Windows e dos sensores do kernel no Linux.

### Memória

| ID | Teste | Ferramenta | Medida | Melhor | Rodada |
|---|---|---|---|---|---|
| MEM-1 | Velocidade da memória | Intel MLC | GB/s | maior | 2 |
| MEM-2 | Tempo de acesso, em repouso e sob carga | Intel MLC | ns | menor | 2 |

O [Intel Memory Latency Checker](https://www.intel.com/content/www/us/en/developer/articles/tool/intelr-memory-latency-checker.html)
existe para Windows e Linux. Espera-se quase empate; uma diferença grande indica problema de configuração.

### Navegador

| ID | Teste | Ferramenta | Medida | Melhor | Rodada |
|---|---|---|---|---|---|
| WEB-1 | Resposta de páginas | Speedometer 3.1 | pontos | maior | 1 |
| WEB-2 | JavaScript e WebAssembly pesados | JetStream 3 | pontos | maior | 2 |
| WEB-3 | Animação e gráficos | MotionMark | pontos | maior | 2 |

Usar a mesma versão do Chrome, com perfil novo e sem extensões.

### Vídeo e gráficos

| ID | Teste | Ferramenta | Medida | Melhor | Rodada |
|---|---|---|---|---|---|
| GPU-1 | Gráficos 3D em Vulkan | GravityMark | quadros/s | maior | 1 |
| GPU-2 | Converter vídeo pela GPU | FFmpeg com Quick Sync (H.264, HEVC, AV1) | quadros/s | maior | 1 |
| GPU-3 | Jogo de Windows | Jogo com benchmark interno; Proton no Linux | média e 1% piores quadros | maior | 2 |

**GPU-3** compara o jogo nativo no Windows com a camada Proton. Falta escolher o jogo.

### Inteligência artificial

| ID | Teste | Ferramenta | Medida | Melhor | Rodada |
|---|---|---|---|---|---|
| IA-1 | Modelo de visão em CPU, GPU e NPU | OpenVINO `benchmark_app` | inferências/s e latência | maior; menor | 2 |
| IA-2 | Modelo de linguagem local | llama.cpp `llama-bench`, CPU e Vulkan | tokens/s | maior | 2 |

**IA-1:** a [lista oficial do OpenVINO](https://docs.openvino.ai/systemrequirements) não inclui o Fedora
entre os sistemas com suporte a GPU e NPU. Se não funcionar, o resultado é registrado como "não roda".

### Disco

| ID | Teste | Ferramenta | Medida | Melhor | Rodada |
|---|---|---|---|---|---|
| SSD-1 | Leitura e gravação sequencial | fio, blocos de 1 MiB | MB/s | maior | 2 |
| SSD-2 | Leitura e gravação aleatória | fio, blocos de 4 KiB, fila 1 e 32 | IOPS e latência | maior; menor | 2 |
| SSD-3 | Muitos arquivos pequenos | `git clone` local e `git status` | segundos | menor | 2 |
| SSD-4 | Leitura e gravação ao mesmo tempo (50/50) | fio, blocos de 4 KiB e 64 KiB | IOPS e MB/s | maior | 2 |
| SSD-5 | Banco de dados com gravações pequenas | SQLite, modo WAL com `synchronous=FULL` | transações/s | maior | 2 |

**Só valem se os dois sistemas estiverem no mesmo SSD.** Com o Linux em um SSD externo, não entram na comparação.
O fio usa `direct=1`, com `windowsaio` no Windows e `io_uring` no Linux.

### Rede

| ID | Teste | Ferramenta | Medida | Melhor | Rodada |
|---|---|---|---|---|---|
| NET-1 | Velocidade do Wi-Fi | iperf3 com outro PC ligado por cabo | Mbit/s | maior | 2 |
| NET-2 | Resposta do Wi-Fi com a rede ocupada | `ping` ao outro PC durante o NET-1 | ms e % de perda | menor | 2 |

Manter o mesmo lugar, a mesma rede e a mesma banda.

### Bateria e suspensão

| ID | Teste | Como medir | Medida | Melhor | Rodada |
|---|---|---|---|---|---|
| BAT-1 | Parado, com a tela ligada | 1 h na área de trabalho | watts | menor | 1 |
| BAT-2 | Vídeo local em tela cheia | 1 h, mesmo arquivo 1080p e mesmo player | watts | menor | 1 |
| BAT-3 | Navegação | 1 h, mesma sequência automática de páginas | watts | menor | 2 |
| BAT-4 | Suspenso | 8 h com a tampa fechada | % de bateria perdida | menor | 1 |
| BAT-5 | Desempenho fora da tomada | CPU-1 e WEB-1 na bateria | % do valor na tomada | maior | 1 |

Os watts saem da carga (mWh) no início e no fim: `powercfg /batteryreport` no Windows e
`/sys/class/power_supply/BAT*/` no Linux. Um SSD externo também consome bateria: para comparar, deixe-o
conectado também no Windows, e mesmo assim trate o resultado como aproximado.

### Sistema

| ID | Teste | Como medir | Medida | Melhor | Rodada |
|---|---|---|---|---|---|
| SIS-1 | Tempo para ligar | Vídeo da tela, do logo da Dell ao login, sem contar a digitação de senhas | segundos | menor | 2 |
| SIS-2 | Memória em repouso | 5 min após o login | GB em uso | menor | 1 |
| SIS-3 | Voltar da suspensão | Vídeo da tela, 10 vezes | segundos e falhas | menor | 2 |
| SIS-4 | Resposta com o PC ocupado | WEB-1 durante a compilação do CPU-4 | % do valor sem carga | maior | 2 |
| SIS-5 | Criar processos e alternar entre eles | Programa pequeno em Go, o mesmo código nos dois | processos/s e µs por troca | maior; menor | 2 |
| SIS-6 | Resposta com a memória quase cheia | WEB-1 com 90% da RAM ocupada por dados de compressão mista | % do valor sem carga | maior | 2 |

**SIS-1** também depende do disco e só é comparável no mesmo SSD.
**SIS-2** é informativo, porque cada sistema conta o cache de um jeito.
**SIS-6** compara a memória comprimida do Windows com o zram ou o swap de cada distro.

## Regras para a comparação ser justa

1. **Direto no hardware.** Nada em máquina virtual nem no WSL.
2. **Mesma máquina, mesma BIOS** e mesmas configurações de BIOS em todos os sistemas.
3. **Mesma versão das ferramentas** e mesmos arquivos de entrada, anotados junto do resultado.
4. **Energia:** na tomada e no modo de desempenho máximo, exceto os testes `BAT`, que usam o modo equilibrado.
   Brilho da tela fixo e igual, medido na prática e não só pela porcentagem.
5. **Sistema como o usuário usa:** atualizado, com antivírus, criptografia de disco e proteções padrão ligados.
   Anotar o estado do BitLocker/LUKS e da Integridade de Memória do Windows.
6. **Antes de medir:** reiniciar, esperar 10 min e pausar atualizações, indexação e sincronização. Mesmo ambiente e superfície.
7. **Repetições:** 5 vezes, descartando a primeira e usando a mediana das outras 4. `CPU-6` e `BAT-1` a `BAT-4` rodam 2 vezes.
   `SIS-2` é medido uma vez por inicialização, em 3 inicializações.
   Se a variação passar de 5%, repetir.
8. **Refazer a base** quando a BIOS, o Windows ou a versão de uma ferramenta mudar.

O Geekbench gratuito [salva os resultados on-line](https://geekbench.com/editions); o modo offline e a linha de
comando exigem a versão Pro. No Blender Benchmark, [publicar é opcional](https://opendata.blender.org/about/).

## Como rodar a rodada 1

Um único script, `bench.py`, roda nos dois sistemas. Ele só precisa do Python 3.11 ou mais novo,
**não instala programas e não muda configurações**.

**1. Instale as ferramentas**, com a mesma versão em todos os sistemas: 7-Zip, Go, Google Chrome, FFmpeg com Quick Sync,
mpv, [Blender Benchmark](https://opendata.blender.org/) (versão de linha de comando), GravityMark e Geekbench 7.
Se o script não achar alguma, copie `ferramentas.exemplo.json` para `ferramentas.json` e ajuste os caminhos.
As versões do Blender e do GravityMark são sempre informadas nesse arquivo.
O Blender e as cenas precisam ser baixados antes:

```bash
benchmark-launcher-cli blender list
benchmark-launcher-cli blender download VERSAO
benchmark-launcher-cli scenes download --blender-version VERSAO monster junkshop classroom
```

**2. Confira o PC e rode os testes.** No Windows, use `--sistema windows`; no Linux, o nome da distro.

```bash
python bench.py ambiente                                  # o que será registrado
python bench.py listar --sistema windows                  # o que já foi medido

# Na tomada, no modo de desempenho máximo
python bench.py rodar CPU-2 CPU-3 CPU-4 WEB-1 GPU-1 GPU-2 --sistema windows
python bench.py rodar CPU-6 --sistema windows             # 20 min, rodar 2 vezes

# Na bateria, no modo equilibrado
python bench.py rodar BAT-5 --sistema windows
python bench.py rodar BAT-1 --sistema windows             # 1 h, rodar 2 vezes
python bench.py rodar BAT-2 --sistema windows             # 1 h, rodar 2 vezes
python bench.py rodar BAT-4 --sistema windows             # antes e depois das 8 h suspenso

python bench.py rodar SIS-2 --sistema windows             # 5 min após o login, em 3 inicializações
```

**3. Digite o Geekbench.** A linha de comando dele é paga, então rode pela janela e registre cada uma das 5 vezes:

```bash
python bench.py registrar CPU-1 um_nucleo=2400 varios_nucleos=11000 --versao 7.1.0 --sistema windows
python bench.py registrar BAT-5 um_nucleo=2000 varios_nucleos=9000 --versao 7.1.0 --sistema windows
```

**4. Compare**, depois de medir uma distro:

```bash
python bench.py comparar --saida resultados/RESUMO.md
```

Detalhes que importam:

- **Condições:** o script recusa medir em máquina virtual, no modo de energia errado, com a tomada errada,
  logo após ligar ou com outros programas usando mais de 8% do processador.
  `--ignorar-condicoes` mede mesmo assim, mas deixa o resultado fora da comparação.
- **WEB-1 e BAT-5:** deixe a janela do Chrome visível até o fim.
- **Windows:** se `python` abrir a Microsoft Store, use `py`.
- **CPU-4:** qualquer Go recente serve. Ele baixa sozinho a versão exata do teste e o código do GitHub CLI.
- **GPU-2 e BAT-2:** o vídeo de teste é criado em `trabalho/video.mp4` na primeira vez. Copie esse arquivo para os outros
  sistemas; o script confere se é o mesmo.
- **CPU-6 no Windows:** para registrar temperatura, frequência e consumo, comece um registro em CSV no HWiNFO, em inglês,
  e use `--hwinfo ARQUIVO.csv`. No Linux a leitura é automática, e o consumo exige rodar com `sudo`.
- **BAT-1 e BAT-2:** desative o bloqueio e o desligamento da tela antes de começar.
- **Não funcionou?** `python bench.py nao-roda GPU-2 --motivo "sem AV1" --sistema fedora-kde`.
- Os resultados ficam em `resultados/<sistema>/`, um arquivo por teste, para serem enviados ao repositório.

## Como ler o resultado

- **Maior é melhor:** `distro / Windows × 100`
- **Menor é melhor:** `Windows / distro × 100`

Acima de 100, a distro foi melhor que o Windows. Uma diferença menor que a variação entre as repetições é empate.
O resumo traz uma média geométrica por categoria, sem nota única, porque ela esconderia, por exemplo,
uma distro rápida que gasta mais bateria. Teste que não roda aparece como "não roda" e fica fora da média.

Cada resultado registra: data, saúde e temperatura do SSD (`smartctl`), sistema e versão, kernel ou build, versão da BIOS e dos drivers de vídeo,
disco usado, modo de energia, versão da ferramenta e todos os valores medidos, além da mediana.
Números de série, nome do PC, IPs e endereços MAC não entram, porque o repositório é público.

## Referência

`MEM-1`, `MEM-2`, `SSD-4`, `NET-2`, o registro da saúde do SSD e o cuidado de ocultar dados da máquina foram inspirados no
[lowendaff_bench](https://github.com/Lowendaff/lowendaff_bench). A ferramenta em si não é usada: ela só roda
em Linux e é voltada a servidores, então não mede a base Windows.

`SSD-5`, `SIS-5`, `SIS-6` e o registro de frequência e consumo no `CPU-6` foram inspirados no
[cbench](https://github.com/mvaisakh/cbench), que mede partes internas do kernel Linux, exige root e também não roda no
Windows. Aqui, cada ideia vira um teste que roda nos dois sistemas.
