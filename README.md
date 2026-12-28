# bazzite-image

Imagem [bootc](https://github.com/bootc-dev/bootc) pessoal, baseada no
[Bazzite DX](https://github.com/ublue-os/bazzite-dx) (KDE) e ajustada para um
notebook com Intel Core Ultra. Ela remove jogos, Docker, ROCm, firmwares e outros
pacotes sem uso neste equipamento e mantém VS Code, Podman, virt-manager,
`rclone` e `restic`.

## Instalação

Na primeira vez, a partir de um sistema bootc (Bazzite, Bluefin, Fedora Atomic etc.):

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
- Kernel e initramfs são os da base Bazzite, sem alterações. A imagem só acrescenta
  argumentos de boot e bloqueios de módulos de [segurança](#segurança). O kernel escolhe
  `i915` para a GPU e carrega `intel_vpu` para a NPU.
- A webcam detectada no host é **USB/UVC**, não MIPI/IPU6, e não precisa do stack
  `ipu6epmtl`. O Bazzite já fornece `v4l2loopback`, Bluetooth, SMART, ZSA e zram.
- O leitor de impressão digital (Broadcom `0a5c:5865`) **não funciona**: o libfprint
  não tem suporte a ele. A imagem não inclui drivers não oficiais.

### Hibernação: configuração local necessária

A imagem fornece `HibernateMode=shutdown` e `HibernateDelaySec=30min`, mas
**não muda automaticamente a ação da tampa**. No host
inspecionado, o destino de resume ainda não estava configurado. Primeiro configure
swap persistente e retomada seguindo o [guia de swap do Bazzite](https://docs.bazzite.gg/Advanced/swapfile/),
verifique as restrições de Secure Boot/lockdown e teste a hibernação manualmente.
Zram sozinho não armazena uma imagem de hibernação.

Não copie `mainLuks`, `/dev/nvme0n1p2`, `resume_offset=533760` ou UUIDs da referência.
Para swapfile Btrfs, o offset deve ser calculado **nesta instalação** com
`btrfs inspect-internal map-swapfile -r CAMINHO_DO_SWAPFILE` e recalculado se o
arquivo for recriado ou movido. Nenhum disco/swap é criado ou alterado pelo build.

Após validar a retomada, a política de tampa da referência pode ser instalada:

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

- `Containerfile` usa a tag `stable` do Bazzite DX, sem digest fixo. O build diário
  sempre parte da base mais recente e recebe as correções de kernel e desktop.
- `build_files/build.sh` instala a política de assinatura, remove pacotes sem uso e
  instala o suporte a Intel. O build falha se a remoção quebrar algum pacote mantido.
- `system_files/` é copiado para a raiz da imagem.

Antes de publicar, o [workflow](./.github/workflows/build.yml) roda `shellcheck` e os
testes unitários, confere a política de assinatura e inicia a imagem em uma VM. Se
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

## Gerar a ISO

Na aba Actions, abra [Build ISO](./.github/workflows/build-disk.yml) e clique
em **Run workflow**. A ISO usa a imagem publicada e fica nos artefatos da execução ou,
opcionalmente, em um bucket S3 configurado pelos segredos `S3_PROVIDER`,
`S3_BUCKET_NAME`, `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY`, `S3_REGION` e
`S3_ENDPOINT`. Para gerar localmente, use `just build` e depois `just build-iso`.

O instalador fica em `installer/`: um ambiente Fedora com Anaconda que leva a imagem
embutida. Antes de liberar a ISO, o workflow faz uma instalação completa em VM,
confere o LUKS e inicia o sistema instalado.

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
