# bazzite-image

Imagem [bootc](https://github.com/bootc-dev/bootc) pessoal, baseada no Fedora
Atomic KDE (Kinoite) e ajustada para um notebook com Intel Core Ultra. Ela instala
os recursos do [Bazzite DX](https://github.com/ublue-os/bazzite-dx), como kernel,
drivers, codecs, `ujust`, VS Code, Podman e virt-manager, e acrescenta `rclone` e
`restic`. Ficam de fora jogos, modo portátil, NVIDIA, AMD, Docker, ROCm, a loja de
aplicativos e outros pacotes sem uso neste equipamento. Apps gráficos são instalados
com `flatpak install`.

## Instalação

Na primeira vez, a partir de um sistema bootc (Fedora Atomic, Bazzite, Bluefin etc.):

```bash
sudo bootc switch ghcr.io/joserenatovicente/bazzite-image:latest
systemctl reboot
```

A imagem traz a chave pública e a política que exige sua assinatura. Depois de
iniciar nela, ative a verificação obrigatória também no bootc:

```bash
sudo bootc switch --enforce-container-sigpolicy ghcr.io/joserenatovicente/bazzite-image:latest
```

As atualizações seguintes chegam por `sudo bootc upgrade`. Se algo der errado,
`sudo bootc rollback` volta para a versão anterior.

Para verificar uma imagem manualmente:

```bash
cosign verify --key cosign.pub ghcr.io/joserenatovicente/bazzite-image:latest
```

## Hardware desta imagem: Intel Core Ultra 7 / Meteor Lake

Perfil adaptado da configuração NixOS de um Latitude 7450 para o host real:
**Dell Latitude 5450, Core Ultra 7 165U, GPU Intel `8086:7d45` e NPU `8086:7d1d`**.
As mudanças são aplicadas na imagem; o build não reconfigura o host.

- O build instala microcódigo, firmwares Intel/SOF, VA-API
  (`libva-intel-media-driver`/iHD), oneVPL, OpenCL/Level Zero para a GPU
  (`intel-compute-runtime`) e o runtime Level Zero da NPU (`intel-npu-driver`).
- O kernel é o do Bazzite (série `ogc`), com os mesmos ajustes, e a imagem acrescenta
  argumentos de boot e bloqueios de módulos de [segurança](#segurança). O kernel escolhe
  `i915` para a GPU e carrega `intel_vpu` para a NPU.
- A webcam detectada no host é **USB/UVC**, não MIPI/IPU6, e não precisa do stack
  `ipu6epmtl`. A imagem já fornece `v4l2loopback`, Bluetooth, SMART, ZSA e zram.
- O leitor de impressão digital (Broadcom `0a5c:5865`) **não funciona**: o libfprint
  não tem suporte a ele. A imagem não inclui drivers não oficiais.

### Touchpad

A rolagem segue o padrão do Windows: ao mover dois dedos para baixo, o conteúdo desce
junto. O padrão do KDE é o contrário. O mouse não muda. Para trocar, use Configurações do
Sistema > Mouse e touchpad > Touchpad; a sua escolha tem prioridade sobre a da imagem.

### Hibernação

Vem desativada, porque precisa de um arquivo de swap do tamanho da RAM no seu disco:

```bash
ujust hibernation enable
systemctl reboot
systemctl hibernate        # depois de reiniciar; salve seu trabalho antes
```

**Só funciona com o Secure Boot desligado.** Com ele ligado, o kernel bloqueia a
hibernação, porque não consegue verificar se a imagem salva no disco foi alterada.
Não há contorno seguro; o comando avisa e não altera nada. A memória é gravada no
disco, então o comando também recusa um disco sem criptografia.

`ujust hibernation disable` apaga o arquivo e desfaz a configuração. A imagem **não muda
a ação da tampa**. Depois de testar a retomada, você pode suspender e hibernar após 30
minutos ao fechá-la:

```bash
sudo install -Dm644 /usr/share/bazzite-image/hibernate/logind.conf \
  /etc/systemd/logind.conf.d/60-suspend-then-hibernate.conf
```

Reinicie para aplicar e confira também a ação da tampa no KDE PowerDevil, que pode
assumir esse controle no lugar do logind.

### Validação após iniciar a nova imagem

```bash
lspci -nnk -d 8086:7d45  # deve mostrar i915
lspci -nnk -d 8086:7d1d  # deve mostrar intel_vpu
vainfo                 # VA-API/iHD
clinfo -l              # dispositivo OpenCL Intel
ls -l /dev/accel/      # dispositivo da NPU; inferência depende da aplicação
```

Serviços pessoais (WireGuard, backups, compartilhamentos, WWAN/FoxFlss), segredos,
layout Btrfs/LUKS e identificadores da instalação NixOS não são importados.

## Segurança

Configurações inspiradas no [secureblue](https://secureblue.dev/features), limitadas ao
que tem pouco risco para este uso. O USBGuard não faz parte da imagem.

| Proteção | O que muda no uso | Como desfazer |
| --- | --- | --- |
| Firewall sem nenhuma porta aberta | KDE Connect, compartilhamentos e servidores locais não recebem conexões da rede | `sudo firewall-cmd --permanent --zone=closed --add-service=kdeconnect && sudo firewall-cmd --reload` |
| Ajustes de kernel (sysctl) e ptrace restrito | Anexar um depurador a um processo já aberto exige root | Arquivo em `/etc/sysctl.d/` com `kernel.yama.ptrace_scope = 0` |
| Argumentos de boot que limpam a memória | Pequeno custo de desempenho | `sudo rpm-ostree kargs --delete=init_on_free=1` |
| Protocolos, FireWire e sistemas de arquivos raros bloqueados | SCTP, FireWire, HFS e outros não carregam | Cópia editada de `90-bazzite-image-unused.conf` em `/etc/modprobe.d/` |
| DNS criptografado pelo Quad9 | O Quad9 recebe as consultas DNS, exceto os domínios próprios de uma VPN | Veja [DNS](#dns) |
| Hora autenticada (NTS) do NTP.br e da Cloudflare | Redes que bloqueiam NTS não sincronizam a hora | Edite `/etc/chrony.conf` |
| MAC aleatório por rede, estável em cada uma | Redes com lista de MACs ou IP reservado precisam do novo endereço | `nmcli connection modify NOME 802-11-wireless.cloned-mac-address permanent` (cabo: `802-3-ethernet`) |
| Coredumps desativados | Travamentos não geram arquivo de depuração | Arquivo em `/etc/sysctl.d/` com `kernel.core_pattern` |
| Conta bloqueada por 24 h após 50 senhas erradas | Reiniciar zera a contagem | `/etc/security/faillock.conf` |
| Impressão (cups), localização (geoclue) e passim desativados | Não imprime nem detecta a localização | `sudo systemctl unmask cups.service cups.socket cups.path && sudo systemctl enable --now cups.socket` |
| Downloads de temas e extensões do KDE bloqueados | O botão "Obter novos" some | Remova `ghns=false` de `/etc/xdg/kdeglobals` |
| Miniaturas desativadas | Arquivos mostram só o ícone | Marque os tipos em Dolphin > Configurar > Pré-visualizações |

Em um sistema já instalado, arquivos de `/etc` que você editou antes não são
substituídos. Compare com `sudo ostree admin config-diff`.

### Disco preso ao TPM

Opcional, para sistemas instalados com LUKS2:

```bash
ujust disk-lock enable
```

Você continua digitando a mesma senha ao ligar, mas ela só funciona junto com o chip TPM
deste computador. Quem copiar ou retirar o disco não consegue abri-lo só com a senha.

- O comando mostra uma **chave de recuperação**. Guarde-a fora do computador: sem ela, um
  TPM apagado, uma placa-mãe trocada ou uma senha esquecida significam **perder os dados**.
- Depois de até cinco senhas erradas, o boot pede a chave de recuperação. O TPM pode então
  recusar até a senha certa por um tempo.
- Atualizar a BIOS ou mudar o Secure Boot não exige a chave, a menos que o TPM seja apagado.
- `ujust disk-lock disable` volta à senha comum. Use-o antes de trocar a placa-mãe ou mover
  o disco. Ele aceita a senha ou a chave de recuperação.

Prefira este comando ao `setup-luks-tpm-unlock`, herdado do Bazzite, que mantém a senha antiga
válida em qualquer computador e não cria uma chave de recuperação.

### SSH

Conexões que caem são encerradas em cerca de 45 segundos, em vez de travar o terminal. O
que estiver em `~/.ssh/config` tem prioridade.

`ujust ssh-tpm-key enable` cria uma chave SSH guardada no TPM, que não pode ser copiada para
outro computador, e mostra a parte pública para você cadastrar. Programas abertos na sua
sessão ainda podem usá-la.

- O `ssh-tpm-agent` vem do Homebrew, porque o Fedora ainda não o oferece. Atualize-o com
  `brew upgrade`.
- O comando dá ao usuário conectado acesso ao TPM. Um programa malicioso na sua sessão
  poderia apagar o chip: isso não revela a senha do disco, mas faria o `disk-lock` pedir a
  chave de recuperação e inutilizaria a chave SSH.
- `ujust ssh-tpm-key disable` remove esse acesso.

### DNS

Redes com tela de login (hotéis, aeroportos) podem bloquear o DNS criptografado. Para
usar o DNS da rede, desative a configuração:

```bash
sudo mkdir -p /etc/systemd/resolved.conf.d
sudo ln -s /dev/null /etc/systemd/resolved.conf.d/40-bazzite-image-dns.conf
sudo systemctl restart systemd-resolved
```

Para reativar, apague o link e reinicie o serviço. Contêineres do Podman consultam o
DNS diretamente, sem criptografia.

## Desempenho

Ajustes inspirados no [Omarchy](https://github.com/omacom/omarchy). O ganho ainda não
foi medido neste notebook.

| Ajuste | O que muda no uso | Como desfazer |
| --- | --- | --- |
| Perfil Meteor Lake do `intel-lpmd` ativo nos modos Equilibrado e Economia | A preferência de energia do processador acompanha a carga, no lugar do valor fixo do TuneD. No modo Desempenho nada muda | `sudo systemctl disable --now intel_lpmd.service` |
| Frequência sobe logo após leituras de disco ou rede | Resposta mais rápida, com possível gasto extra de bateria | `sudo ln -s /dev/null /etc/tmpfiles.d/90-bazzite-image-performance.conf` e reinicie (desfaz também as páginas grandes) |
| Páginas grandes de memória só para programas que pedem | Menos memória desperdiçada e menos pausas | Mesmo comando acima |
| Recuperação de memória antecipada e gravação em disco em lotes menores | Menos travadas com a RAM quase cheia. No modo Desempenho, o TuneD usa os próprios limites de gravação | Apague `/etc/sysctl.d/90-bazzite-image-memory.conf` e reinicie |
| Espera de 5 s ao desligar (15 s no Bazzite) | Programas e contêineres que demorarem mais são encerrados à força | Arquivo `zzz-local.conf` com `[Manager]` e `DefaultTimeoutStopSec=15s` em `/etc/systemd/system.conf.d/` e `/etc/systemd/user.conf.d/` |

Para conferir no notebook:

```bash
systemctl status intel_lpmd thermald
cat /sys/devices/system/cpu/intel_pstate/hwp_dynamic_boost   # 1
```

## Como o build funciona

- `Containerfile` parte de `quay.io/fedora-remix-atomic-desktops-preview/kde`, as
  imagens bootc dos mantenedores do Fedora Atomic. Elas ainda são uma prévia e o
  sistema se identifica como "Fedora Remix". A tag não tem digest fixo, então o build
  diário recebe as correções do Fedora. A base não é verificada por assinatura.
- O kernel e os módulos vêm das imagens `akmods` do Universal Blue, e o Homebrew, da
  imagem `brew`. Os arquivos de configuração do Bazzite vêm de um commit fixo no
  `Containerfile`. Para receber mudanças do Bazzite, atualize esse commit.
- A versão do Fedora (`FEDORA_VERSION`) só muda quando você a altera.
- `build_files/build.sh` remove da base os pacotes sem uso, chama `bazzite.sh` para
  instalar os recursos do Bazzite (lista de arquivos em `bazzite-files.txt`), instala
  o suporte a Intel e as proteções desta imagem e chama `finalize.sh`. O build falha
  se a remoção quebrar algum pacote mantido.
- `system_files/` é copiado para a raiz da imagem.

Antes de publicar, o [workflow](./.github/workflows/build.yml) roda `shellcheck` e os
testes unitários, confere a política de assinatura, inicia a imagem em uma VM e testa
`disk-lock` e `hibernation` em outra, com disco criptografado e TPM emulado. Se
qualquer etapa falhar, `latest` continua na última versão boa. Cada build recebe tags
com a data e o commit, por exemplo `latest-20261015-231563e`.

O segredo `SIGNING_SECRET` do repositório guarda a chave privada do cosign. Nunca
envie `cosign.key` para o Git. Ao trocar a chave, atualize `cosign.pub` e
`system_files/etc/pki/containers/bazzite-image.pub`. Sistemas que já exigem a chave
antiga recusam imagens assinadas só com a nova, então planeje uma transição.

## Uso local

Requer `just`, `podman` e `jq`. Os valores padrão ficam em `image-template.env`.

| Comando | O que faz |
| --- | --- |
| `just build` | Constrói a imagem |
| `just ostree-rechunk` | Redivide as camadas para atualizações menores |
| `just build-qcow2`, `build-raw`, `build-iso` | Gera um disco ou instalador da imagem local |
| `just run-vm-qcow2` | Abre a imagem em uma VM no navegador |
| `just spawn-vm rebuild=1` | Reconstrói e abre a VM com `systemd-vmspawn` |
| `just lint`, `just format`, `just check` | Verifica e formata os scripts |
| `python3 -m unittest discover -s tests -v` | Testes unitários, sem tocar no hardware |
| `tests/boot-vm.sh localhost/bazzite-image:latest` | Teste de boot (requer KVM, QEMU, OVMF e root) |
| `tests/features-vm.sh localhost/bazzite-image:latest` | Teste de `disk-lock` e `hibernation` (requer também `swtpm`) |

## Gerar a ISO

Na aba Actions, abra [Build ISO](./.github/workflows/build-disk.yml) e clique
em **Run workflow**. A ISO usa a imagem publicada e fica nos artefatos da execução ou,
opcionalmente, em um bucket S3 configurado pelos segredos `S3_PROVIDER`,
`S3_BUCKET_NAME`, `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY`, `S3_REGION` e
`S3_ENDPOINT`. Para gerar localmente, use `just build` e depois `just build-iso`.

O instalador fica em `installer/`: um ambiente Fedora com Anaconda que leva a imagem
embutida. Antes de liberar a ISO, o workflow instala em um disco USB de uma VM,
confere o LUKS e que o disco interno não mudou, e inicia só pelo disco USB, com
Secure Boot ligado.

### Testar em um SSD externo, com o Windows no disco interno

O sistema inteiro fica no SSD externo, incluindo `/boot` e a partição EFI. Você precisa de
um pendrive para a ISO e de outro disco, de pelo menos 64 GB, que **será apagado**.

1. **No Windows, guarde a chave de recuperação do BitLocker** fora do computador. Em
   contas Microsoft, ela costuma estar em <https://account.microsoft.com/devices/recoverykey>.
   Depois, suspenda a proteção em um PowerShell de administrador:
   `Suspend-BitLocker -MountPoint "C:" -RebootCount 0`. Instalar muda a ordem de boot, e
   o Windows pode pedir a chave por causa disso.
2. Grave a ISO no pendrive, conecte o SSD externo e ligue o notebook com **F12** para
   escolher o pendrive.
3. No instalador, abra **Destino da instalação** e marque **só o SSD externo**. Confira
   o modelo e o tamanho. Com mais de um disco, nenhum vem marcado. Se pedir espaço, apague
   apenas partições do SSD externo.
4. Defina a senha do LUKS e instale. O instalador recusa um layout sem criptografia ou com
   as partições de boot em um disco diferente do sistema.
5. No primeiro boot pelo SSD, uma tela azul (MokManager) pode aparecer. Escolha
   **Enroll MOK**, **Continue**, **Yes**, digite `universalblue` e reinicie. Isso registra
   a chave do kernel da imagem para o Secure Boot. O teclado ali é o americano.
6. Volte ao Windows, confirme que ele inicia e reative a proteção:
   `Resume-BitLocker -MountPoint "C:"`.

Para escolher o sistema, use o F12. Com o SSD desconectado, o Windows inicia normalmente.
A instalação põe o Linux em primeiro na ordem de boot; para voltar o Windows ao topo, mude
a ordem na BIOS **antes** de reativar o BitLocker.

- **Não é preciso desligar o Secure Boot.** Se o notebook recusar o pendrive ou o SSD, veja
  na BIOS se a chave "Microsoft UEFI CA" está ativa. A Dell envia alguns Latitude com ela
  [desativada](https://www.dell.com/support/kbdoc/en-us/000220666/latitude-xx40-and-latitude-5330-laptops-may-ship-with-the-uefi-ca-disabled).
  O 5450 não está nessa lista. Mude isso só com o BitLocker suspenso.
- **Não desconecte o SSD com o sistema ligado.** Prefira uma porta USB-C ou Thunderbolt.
- **Benchmarks:** CPU, GPU e memória são comparáveis com o disco interno. Resultados de disco
  e tempo de boot não são, porque dependem da conexão USB.
- **Para passar ao SSD interno**, faça backup do Windows e instale de novo pela ISO. Marcar o
  disco interno e liberar todo o espaço apaga o Windows.

### Criptografia obrigatória

A ISO já seleciona LUKS2 e pede a senha durante a instalação. A senha nunca fica
gravada na ISO. Se outro particionamento deixar a raiz, outra partição de dados ou o
swap sem criptografia, a instalação é interrompida antes de copiar o sistema,
com um erro genérico do Anaconda. Só
`/boot` e a partição EFI ficam abertas, porque o boot precisa delas. Em máquinas com
mais de um disco, confira quais estão selecionados.

- **qcow2 e raw** não passam pelo instalador e não são criptografados. Use-os só para
  testes locais em VM.
- **Sistemas já instalados** não mudam: `bootc switch` e `bootc upgrade` não alteram
  partições. Confira com `lsblk -o NAME,TYPE,MOUNTPOINTS`: a raiz deve estar em um item
  do tipo `crypt`. Se não estiver, faça backup e reinstale pela ISO.
