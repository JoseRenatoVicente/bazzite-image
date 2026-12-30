"""Lê o estado da máquina no Windows e no Linux, sem alterar nada.

Não coleta número de série, nome do PC, IP nem endereço MAC: os resultados são públicos.
"""

import ctypes
import json
import os
import platform
import re
import shutil
import subprocess
import time
from pathlib import Path

WINDOWS = os.name == "nt"
DMI = Path("/sys/class/dmi/id")
ENERGIA = Path("/sys/class/power_supply")

# Modo de energia escolhido em Configurações > Sistema > Energia.
MODOS_WINDOWS = {
    "ded574b5-45a0-4f42-8737-46345c09c238": "desempenho",
    "00000000-0000-0000-0000-000000000000": "equilibrado",
    "961cc777-2547-4f9d-8174-7d86181b8a7a": "economia",
}
PLANOS_DESEMPENHO = (
    "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c",
    "e9a42b02-d5df-448d-aa00-03f14749eb61",
)


def executar(cmd, limite=60):
    """Saída do comando, ou None se ele não existir ou falhar."""
    try:
        r = subprocess.run(
            cmd, capture_output=True, text=True, encoding="utf-8", errors="replace",
            timeout=limite, check=True,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    return r.stdout.strip()


def powershell(script):
    """Resultado de um script do PowerShell convertido de JSON, ou None."""
    saida = executar([
        "powershell", "-NoProfile", "-NonInteractive", "-Command",
        "[Console]::OutputEncoding=[Text.Encoding]::UTF8;$ErrorActionPreference='Stop';"
        + script + " | ConvertTo-Json -Compress",
    ])
    try:
        return json.loads(saida) if saida else None
    except ValueError:
        return None


def ler(caminho):
    try:
        return Path(caminho).read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return None


def registro(chave, valor):
    import winreg

    try:
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, chave) as k:
            return winreg.QueryValueEx(k, valor)[0]
    except OSError:
        return None


# --- Energia -----------------------------------------------------------------


def bateria():
    """Carga em mWh, capacidade em mWh e se está na tomada. None sem bateria."""
    if WINDOWS:
        d = powershell(
            "$s=Get-CimInstance -Namespace root/wmi BatteryStatus;"
            "$c=Get-CimInstance -Namespace root/wmi BatteryFullChargedCapacity;"
            "[pscustomobject]@{carga=($s|Measure-Object RemainingCapacity -Sum).Sum;"
            "total=($c|Measure-Object FullChargedCapacity -Sum).Sum;"
            "tomada=[bool](@($s|Where-Object PowerOnline).Count)}"
        )
        if not d or not d.get("total"):
            return None
        return {"mwh": d["carga"], "total_mwh": d["total"], "na_tomada": d["tomada"]}
    return bateria_linux(ENERGIA)


def bateria_linux(raiz):
    carga = total = 0
    tomada = False
    for fonte in sorted(Path(raiz).glob("*")):
        tipo = ler(fonte / "type")
        if tipo in ("Mains", "USB"):
            tomada = tomada or ler(fonte / "online") == "1"
        if tipo != "Battery" or ler(fonte / "scope") == "Device":
            continue
        if ler(fonte / "energy_now"):
            carga += int(ler(fonte / "energy_now")) / 1000
            total += int(ler(fonte / "energy_full")) / 1000
        elif ler(fonte / "charge_now"):
            # Tensão nominal nas duas leituras: a tensão atual cai durante a descarga.
            volts = int(ler(fonte / "voltage_min_design") or ler(fonte / "voltage_now")) / 1e6
            carga += int(ler(fonte / "charge_now")) / 1000 * volts
            total += int(ler(fonte / "charge_full")) / 1000 * volts
    if not total:
        return None
    return {"mwh": round(carga), "total_mwh": round(total), "na_tomada": tomada}


def modo_energia(na_tomada=True):
    """desempenho, equilibrado, economia ou None quando não dá para saber."""
    if WINDOWS:
        base = r"SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes"
        if str(registro(base, "ActivePowerScheme")).lower() in PLANOS_DESEMPENHO:
            return "desempenho"
        fonte = "Ac" if na_tomada else "Dc"
        # O valor só existe depois da primeira troca; sem ele, vale o equilibrado.
        modo = registro(base, f"ActiveOverlay{fonte}PowerScheme")
        return MODOS_WINDOWS.get(modo.lower()) if modo else "equilibrado"
    for texto in (
        executar(["powerprofilesctl", "get"]),
        executar(["tuned-adm", "active"]),
        ler("/sys/firmware/acpi/platform_profile"),
    ):
        if texto:
            return classificar_modo(texto)
    return None


def classificar_modo(texto):
    texto = texto.lower()
    # "balanced-performance" é um perfil intermediário, por isso vem primeiro.
    if "balanced" in texto:
        return "equilibrado"
    if "powersave" in texto or "power-saver" in texto or "low-power" in texto:
        return "economia"
    return "desempenho" if "performance" in texto else None


# --- Sistema -----------------------------------------------------------------


def segundos_ligado():
    if WINDOWS:
        ctypes.windll.kernel32.GetTickCount64.restype = ctypes.c_uint64
        return ctypes.windll.kernel32.GetTickCount64() / 1000
    return float(ler("/proc/uptime").split()[0])


def id_inicializacao():
    if WINDOWS:
        return round(time.time() - segundos_ligado())
    return ler("/proc/sys/kernel/random/boot_id")


def mesma_inicializacao(anterior):
    atual = id_inicializacao()
    # No Windows o valor é a hora em que o PC ligou, que varia com o ajuste do relógio.
    return abs(atual - anterior) < 300 if WINDOWS else atual == anterior


def segundos_suspenso():
    """Tempo suspenso desde que ligou. O Windows não oferece um valor confiável."""
    if WINDOWS:
        return None
    return time.clock_gettime(time.CLOCK_BOOTTIME) - time.clock_gettime(time.CLOCK_MONOTONIC)


def memoria_em_uso_gb():
    if WINDOWS:
        class Estado(ctypes.Structure):
            _fields_ = [("tamanho", ctypes.c_ulong), ("carga", ctypes.c_ulong)] + [
                (n, ctypes.c_ulonglong)
                for n in ("total", "livre", "pag_total", "pag_livre", "virt_total",
                          "virt_livre", "extra")
            ]

        e = Estado()
        e.tamanho = ctypes.sizeof(e)
        if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(e)):
            raise ctypes.WinError()
        return (e.total - e.livre) / 2**30
    info = dict(re.findall(r"^(\w+):\s+(\d+)", ler("/proc/meminfo"), re.M))
    return (int(info["MemTotal"]) - int(info["MemAvailable"])) / 2**20


def tempos_cpu():
    """Tempo ocioso e tempo total somados de todos os processadores."""
    if WINDOWS:
        ocioso, nucleo, usuario = (ctypes.c_ulonglong() for _ in range(3))
        if not ctypes.windll.kernel32.GetSystemTimes(
                ctypes.byref(ocioso), ctypes.byref(nucleo), ctypes.byref(usuario)):
            raise ctypes.WinError()
        # No Windows, o tempo de núcleo já inclui o ocioso.
        return ocioso.value, nucleo.value + usuario.value
    campos = [int(v) for v in ler("/proc/stat").splitlines()[0].split()[1:9]]
    return campos[3] + campos[4], sum(campos)


def carga_fundo_pct(segundos=10):
    """Uso do processador por outros programas enquanto o script só espera."""
    ocioso, total = tempos_cpu()
    time.sleep(segundos)
    ocioso_fim, total_fim = tempos_cpu()
    return round(100 * (1 - (ocioso_fim - ocioso) / (total_fim - total)), 1)


def maquina_virtual():
    if WINDOWS:
        d = powershell("Get-CimInstance Win32_ComputerSystem | Select-Object Model,Manufacturer")
        texto = " ".join(str(v) for v in (d or {}).values())
        return bool(re.search(r"virtual|vmware|kvm|qemu|xen", texto, re.I))
    if "microsoft" in platform.release().lower():
        return True
    return (executar(["systemd-detect-virt"]) or "none") != "none"


def disco():
    """Modelo, conexão e criptografia do disco do sistema."""
    if WINDOWS:
        d = powershell(
            "Get-Partition -DriveLetter $env:SystemDrive[0] | Get-Disk |"
            " Select-Object Number,FriendlyName,@{n='Bus';e={[string]$_.BusType}}"
        ) or {}
        cifrado = powershell(
            "[pscustomobject]@{v=(New-Object -ComObject Shell.Application)"
            ".NameSpace($env:SystemDrive).Self.ExtendedProperty("
            "'System.Volume.BitLockerProtection')}"
        ) or {}
        saida = {
            "modelo": d.get("FriendlyName"),
            "conexao": str(d.get("Bus") or "").lower() or None,
            "criptografado": {1: True, 2: False}.get(cifrado.get("v")),
        }
        alvo = f"/dev/pd{d['Number']}" if "Number" in d else None
    else:
        saida, alvo = disco_linux()
    if alvo and shutil.which("smartctl"):
        saida["saude"] = saude_disco(alvo)
    return saida


def disco_linux():
    # Em sistemas com composefs, "/" não aponta para o disco; "/sysroot" e "/var" apontam.
    for ponto in ("/sysroot", "/var", "/"):
        fonte = executar(["findmnt", "-nvo", "SOURCE", ponto])
        if fonte and fonte.startswith("/dev/"):
            break
    else:
        return {"modelo": None, "conexao": None, "criptografado": None}, None
    linhas = executar(["lsblk", "-sJo", "PATH,TYPE,TRAN,MODEL", fonte])
    itens = []

    def descer(nos):
        for no in nos:
            itens.append(no)
            descer(no.get("children", []))

    descer(json.loads(linhas)["blockdevices"] if linhas else [])
    fisico = next((i for i in itens if i["type"] == "disk"), {})
    return {
        "modelo": (fisico.get("model") or "").strip() or None,
        "conexao": fisico.get("tran"),
        "criptografado": any(i["type"] == "crypt" for i in itens),
    }, fisico.get("path")


def saude_disco(alvo):
    """Só saúde e temperatura: a saída completa do smartctl traz o número de série."""
    try:
        r = subprocess.run(["smartctl", "-j", "-a", alvo], capture_output=True, timeout=30)
        d = json.loads(r.stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    saude = {
        "aprovado": d.get("smart_status", {}).get("passed"),
        "temperatura_c": d.get("temperature", {}).get("current"),
        "desgaste_pct": d.get("nvme_smart_health_information_log", {}).get("percentage_used"),
    }
    return saude if any(v is not None for v in saude.values()) else None


def coletar():
    # Antes das outras leituras, que também usam o processador.
    carga = carga_fundo_pct()
    b = bateria()
    dados = {
        "so": platform.system().lower(),
        "arquitetura": platform.machine(),
        "maquina_virtual": maquina_virtual(),
        "na_tomada": b["na_tomada"] if b else None,
        "bateria_pct": round(100 * b["mwh"] / b["total_mwh"]) if b else None,
        "modo_energia": modo_energia(b["na_tomada"] if b else True),
        "carga_fundo_pct": carga,
        "minutos_ligado": round(segundos_ligado() / 60),
        "disco": disco(),
    }
    if WINDOWS:
        bios = r"HARDWARE\DESCRIPTION\System\BIOS"
        versao = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion"
        video = powershell(
            "Get-CimInstance Win32_VideoController | Select-Object -First 1 Name,DriverVersion"
        ) or {}
        protecao = powershell(
            "Get-CimInstance -Namespace root/Microsoft/Windows/DeviceGuard Win32_DeviceGuard"
            " | Select-Object @{n='s';e={$_.SecurityServicesRunning -join ','}}"
        )
        dados |= {
            "sistema_versao": " ".join(str(v) for v in (
                "Windows", registro(versao, "DisplayVersion"),
                f"{registro(versao, 'CurrentBuild')}.{registro(versao, 'UBR')}",
            )),
            "modelo": registro(bios, "SystemProductName"),
            "bios": registro(bios, "BIOSVersion"),
            "cpu": (registro(r"HARDWARE\DESCRIPTION\System\CentralProcessor\0",
                             "ProcessorNameString") or "").strip(),
            "driver_video": f"{video.get('Name')} {video.get('DriverVersion')}",
            "integridade_memoria": "2" in protecao["s"].split(",") if protecao else None,
        }
    else:
        cpu = re.search(r"^model name\s*:\s*(.+)$", ler("/proc/cpuinfo") or "", re.M)
        so = dict(re.findall(r'^(\w+)="?([^"\n]*)', ler("/etc/os-release") or "", re.M))
        mesa = re.search(r"driverInfo\s*=\s*(.+)", executar(["vulkaninfo", "--summary"]) or "")
        dados |= {
            "sistema_versao": so.get("PRETTY_NAME"),
            "imagem": so.get("OSTREE_VERSION") or so.get("IMAGE_VERSION"),
            "kernel": platform.release(),
            "modelo": ler(DMI / "product_name"),
            "bios": ler(DMI / "bios_version"),
            "cpu": cpu[1] if cpu else None,
            "driver_video": mesa[1].strip() if mesa else None,
        }
    return dados


# --- Sensores durante a carga --------------------------------------------------


def sensores_linux():
    """Temperatura, frequência média e contador de energia do processador."""
    temperatura = None
    for zona in Path("/sys/class/thermal").glob("thermal_zone*"):
        if ler(zona / "type") == "x86_pkg_temp":
            temperatura = int(ler(zona / "temp")) / 1000
    freq = [
        int(v) for p in Path("/sys/devices/system/cpu").glob("cpu[0-9]*/cpufreq/scaling_cur_freq")
        if (v := ler(p))
    ]
    # O contador de energia só pode ser lido por root.
    energia = ler("/sys/class/powercap/intel-rapl:0/energy_uj")
    return {
        "hora": time.monotonic(),
        "c": temperatura,
        "ghz": sum(freq) / len(freq) / 1e6 if freq else None,
        "uj": int(energia) if energia else None,
    }
