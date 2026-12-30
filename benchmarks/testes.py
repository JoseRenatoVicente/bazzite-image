"""Os testes da rodada 1. Cada função devolve uma repetição: {métrica: valor}."""

import csv
import ctypes
import hashlib
import json
import os
import re
import shutil
import statistics
import subprocess
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path

import ambiente
from cdp import medir_pagina

AQUI = Path(__file__).resolve().parent
TRABALHO = AQUI / "trabalho"
# O próprio Go baixa e confere esta versão, para que seja a mesma em todos os sistemas.
VERSAO_GO = "go1.27.5"
PROJETO_GO = "github.com/cli/cli/v2@v2.108.0"
CENAS = ("monster", "junkshop", "classroom")
SPEEDOMETER = "https://browserbench.org/Speedometer3.1/?startAutomatically"
RESOLUCAO = (1920, 1080)


class Falha(Exception):
    """Erro com explicação para quem está rodando o teste."""


@dataclass
class Contexto:
    ferramentas: dict = field(default_factory=dict)
    video: Path | None = None
    duracao: int | None = None
    hwinfo: Path | None = None
    url: str = SPEEDOMETER
    extras_chrome: tuple = ()
    # Preenchidos pelos testes e gravados junto do resultado.
    ferramenta: str = ""
    versao: str = ""
    parametros: dict = field(default_factory=dict)
    detalhes: dict = field(default_factory=dict)

    def comando(self, nome, *alternativas):
        if nome in self.ferramentas:
            cmd = self.ferramentas[nome]
            return [cmd] if isinstance(cmd, str) else list(cmd)
        for n in (nome, *alternativas):
            if achado := shutil.which(n):
                return [achado]
        raise Falha(
            f"não achei '{nome}'. Instale o programa ou informe o caminho em "
            f"{AQUI / 'ferramentas.json'} (veja ferramentas.exemplo.json)."
        )


def rodar(cmd, limite=3600, **opcoes):
    """Roda um programa e devolve (stdout, stderr, segundos)."""
    inicio = time.perf_counter()
    try:
        r = subprocess.run(
            [str(c) for c in cmd], capture_output=True, text=True, encoding="utf-8",
            errors="replace", timeout=limite, stdin=subprocess.DEVNULL, **opcoes,
        )
    except OSError as e:
        raise Falha(f"não consegui abrir {cmd[0]}: {e}") from e
    except subprocess.TimeoutExpired as e:
        raise Falha(f"{cmd[0]} passou de {limite} s") from e
    duracao = time.perf_counter() - inicio
    if r.returncode:
        raise Falha(f"{cmd[0]} falhou (código {r.returncode}):\n{(r.stderr or r.stdout)[-1500:]}")
    return r.stdout, r.stderr, duracao


# --- Processador ---------------------------------------------------------------


def ler_7zip(saida):
    media = re.search(r"^Avr:(.*)\|(.*)$", saida, re.M)
    total = re.search(r"^Tot:(.*)$", saida, re.M)
    if not media or not total:
        raise Falha("não entendi a saída do 7-Zip")
    return {
        "compactar": int(media[1].split()[-1]),
        "descompactar": int(media[2].split()[-1]),
        "total": int(total[1].split()[-1]),
    }


def cpu2(ctx):
    cmd = ctx.comando("7z", "7zz")
    saida, _, _ = rodar([*cmd, "b"])
    versao = re.search(r"7-Zip.*?(\d+\.\d+)", saida)
    ctx.ferramenta, ctx.versao = "7-Zip", versao[1] if versao else ""
    return ler_7zip(saida)


def ler_blender(saida):
    """Amostras por minuto de cada cena no JSON do Blender Benchmark."""
    inicio = saida.find("[")
    try:
        cenas = json.loads(saida[inicio:])
        return {
            c["scene"]["label"]: float(c.get("stats", c)["samples_per_minute"]) for c in cenas
        }
    except (ValueError, KeyError, TypeError) as e:
        raise Falha(f"não entendi a saída do Blender Benchmark: {e!r}") from e


def blender(ctx, cenas):
    cmd = ctx.comando("blender-cli", "benchmark-launcher-cli")
    versao = ctx.ferramentas.get("blender-versao")
    if not versao:
        raise Falha("informe 'blender-versao' em ferramentas.json")
    ctx.ferramenta, ctx.versao = "Blender Benchmark", versao
    saida, _, _ = rodar([
        *cmd, "benchmark", *cenas, "--blender-version", versao, "--device-type", "CPU", "--json",
    ])
    # Sem --submit: nada é publicado no Blender Open Data.
    return ler_blender(saida)


def cpu3(ctx):
    r = blender(ctx, CENAS)
    return r | {"total": sum(r.values())}


def cpu4(ctx):
    go = ctx.comando("go")
    base = {k: v for k, v in os.environ.items() if not k.startswith(("CGO_", "GOFLAGS"))}
    base |= {"GOTOOLCHAIN": VERSAO_GO, "GOWORK": "off"}
    versao = re.search(r"go(\d[\w.]*)", rodar([*go, "version"], env=base)[0])[1]
    modulo = json.loads(rodar([*go, "mod", "download", "-json", PROJETO_GO], env=base)[0])
    rodar([*go, "mod", "download"], env=base, cwd=modulo["Dir"])
    ctx.ferramenta, ctx.versao = "Go", versao
    ctx.parametros = {"projeto": PROJETO_GO, "destino": "linux/amd64"}
    pasta = TRABALHO / "go"
    shutil.rmtree(pasta, ignore_errors=True)
    pasta.mkdir(parents=True)
    env = base | {
        "GOOS": "linux", "GOARCH": "amd64", "GOAMD64": "v1", "CGO_ENABLED": "0",
        "GOCACHE": str(pasta / "cache"),
    }
    try:
        # Downloads já foram feitos: o tempo cobre só a compilação, com cache vazio.
        _, _, segundos = rodar(
            [*go, "build", "-a", "-trimpath", "-buildvcs=false", "-o", pasta / "gh", "./cmd/gh"],
            env=env, cwd=modulo["Dir"],
        )
        ctx.detalhes["sha256_programa"] = sha256(pasta / "gh")
    finally:
        shutil.rmtree(pasta, ignore_errors=True)
    return {"tempo": segundos}


class Amostrador(threading.Thread):
    """Lê os sensores do Linux a cada 5 s, em segundo plano."""

    def __init__(self):
        super().__init__(daemon=True)
        self.fim = threading.Event()
        self.amostras = []

    def run(self):
        while True:
            self.amostras.append(ambiente.sensores_linux())
            if self.fim.wait(5):
                self.amostras.append(ambiente.sensores_linux())
                return

    def resumo(self):
        self.fim.set()
        self.join()
        return resumir_sensores(self.amostras)


def resumir_sensores(amostras):
    r = {}
    if c := [a["c"] for a in amostras if a["c"] is not None]:
        r |= {"temperatura_media_c": statistics.mean(c), "temperatura_max_c": max(c)}
    if g := [a["ghz"] for a in amostras if a["ghz"] is not None]:
        r["frequencia_media_ghz"] = statistics.mean(g)
    # O contador volta a zero de tempos em tempos; esses intervalos ficam de fora.
    pares = [
        (b["uj"] - a["uj"], b["hora"] - a["hora"]) for a, b in zip(amostras, amostras[1:])
        if a["uj"] is not None and b["uj"] is not None and b["uj"] >= a["uj"]
    ]
    if tempo := sum(t for _, t in pares):
        r["consumo_medio_w"] = sum(e for e, _ in pares) / 1e6 / tempo
    return {k: round(v, 2) for k, v in r.items()}


COLUNAS_HWINFO = {
    "temperatura": r"^CPU Package \[.C\]",
    "consumo_medio_w": r"^CPU Package Power \[W\]",
    "frequencia_media_ghz": r"^(Core Clocks|Average Effective Clock|Core Effective Clocks)"
                            r".*\[MHz\]",
}


def resumir_hwinfo(caminho):
    """Médias do registro em CSV do HWiNFO, que só existe para Windows."""
    with open(caminho, encoding="cp1252", errors="replace", newline="") as f:
        linhas = list(csv.reader(f))
    if not linhas:
        raise Falha(f"{caminho} está vazio")
    r = {}
    for nome, padrao in COLUNAS_HWINFO.items():
        coluna = next((i for i, t in enumerate(linhas[0]) if re.search(padrao, t)), None)
        if coluna is None:
            continue
        valores = []
        for linha in linhas[1:]:
            try:
                valores.append(float(linha[coluna].replace(",", ".")))
            except (IndexError, ValueError):
                pass  # O HWiNFO repete o cabeçalho no fim do arquivo.
        if not valores:
            continue
        if nome == "temperatura":
            r |= {"temperatura_media_c": statistics.mean(valores),
                  "temperatura_max_c": max(valores)}
        else:
            r[nome] = statistics.mean(valores) / (1000 if nome.endswith("ghz") else 1)
    if not r:
        raise Falha(
            f"não achei as colunas do processador em {caminho}. "
            "Deixe o HWiNFO em inglês e refaça o registro."
        )
    return {k: round(v, 2) for k, v in r.items()}


def cpu6(ctx):
    duracao = ctx.duracao or 20 * 60
    ctx.parametros = {"cena": CENAS[0], "segundos": duracao}
    if ctx.hwinfo and not ctx.hwinfo.exists():
        raise Falha(f"{ctx.hwinfo} não existe. Comece o registro no HWiNFO antes do teste.")
    amostrador = None if ambiente.WINDOWS else Amostrador()
    if amostrador:
        amostrador.start()
    pontos = []
    inicio = time.monotonic()
    try:
        while time.monotonic() - inicio < duracao:
            pontos.append(blender(ctx, CENAS[:1])[CENAS[0]])
            print(f"  {(time.monotonic() - inicio) / 60:.0f} min: {pontos[-1]:.1f} amostras/min")
    finally:
        sensores = amostrador.resumo() if amostrador else {}
    if ctx.hwinfo:
        sensores = resumir_hwinfo(ctx.hwinfo)
    ctx.detalhes.setdefault("execucoes", []).append({"pontos": pontos, "sensores": sensores})
    return {"mantido": manutencao(pontos)}


def manutencao(pontos):
    """Desempenho do último quarto em relação à melhor volta, em %."""
    if len(pontos) < 4:
        raise Falha("a carga contínua teve menos de 4 voltas; aumente a duração")
    return 100 * statistics.mean(pontos[-(len(pontos) // 4):]) / max(pontos)


# --- Navegador -------------------------------------------------------------------


def web1(ctx):
    chrome = ctx.comando("chrome", "google-chrome", "google-chrome-stable")
    valor, versao = medir_pagina(
        chrome, ctx.url, "document.getElementById('result-number')?.textContent",
        TRABALHO / "perfil-chrome", extras=ctx.extras_chrome,
    )
    ctx.ferramenta, ctx.versao = "Speedometer 3.1", versao
    try:
        return {"pontos": float(valor)}
    except ValueError as e:
        raise Falha(f"o Speedometer terminou com '{valor}'") from e


# --- Vídeo e gráficos --------------------------------------------------------------


def gpu1(ctx):
    cmd = ctx.comando("gravitymark", "GravityMark.x64")
    versao = ctx.ferramentas.get("gravitymark-versao")
    if not versao:
        raise Falha("informe 'gravitymark-versao' em ferramentas.json")
    largura, altura = RESOLUCAO
    ctx.ferramenta, ctx.versao = "GravityMark", versao
    ctx.parametros = {"api": "vulkan", "resolucao": f"{largura}x{altura}"}
    pasta = Path(cmd[0]).resolve().parent
    TRABALHO.mkdir(exist_ok=True)
    env = os.environ | {
        "LD_LIBRARY_PATH": os.pathsep.join(
            filter(None, [str(pasta), os.environ.get("LD_LIBRARY_PATH")])),
    }
    saida, erro, _ = rodar([
        *cmd, "-vsync", 0, "-fps", 1, "-benchmark", 1, "-close", 1, "-fullscreen", 1,
        "-times", TRABALHO / "gravitymark.txt", "-width", largura, "-height", altura, "-vulkan",
    ], cwd=pasta, env=env)
    return {"quadros": ler_gravitymark(saida + erro)}


def ler_gravitymark(saida):
    achados = re.findall(r"FPS:\s*([\d.]+)", saida)
    if not achados:
        raise Falha("não achei o resultado na saída do GravityMark")
    return float(achados[-1])


def sha256(caminho):
    with open(caminho, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def preparar_video(ctx):
    """Vídeo 1080p60 de 60 s a 8 Mb/s. Os dois sistemas precisam usar o mesmo arquivo."""
    destino = ctx.video or TRABALHO / "video.mp4"
    if not destino.exists():
        if ctx.video:
            raise Falha(f"{destino} não existe")
        TRABALHO.mkdir(exist_ok=True)
        print("  criando o vídeo de teste; copie-o depois para os outros sistemas")
        parcial = destino.with_suffix(".parcial.mp4")
        rodar([
            *ctx.comando("ffmpeg"), "-y", "-f", "lavfi", "-i",
            "testsrc2=size=1920x1080:rate=60:duration=60,noise=alls=8:allf=t,format=yuv420p",
            "-c:v", "libx264", "-preset", "fast", "-b:v", "8M", "-maxrate", "12M",
            "-bufsize", "16M", "-map_metadata", "-1", "-fflags", "+bitexact", parcial,
        ])
        parcial.replace(destino)
    ctx.parametros["video_sha256"] = sha256(destino)
    return destino


def converter(ctx, video, entrada, codec, opcoes):
    _, erro, segundos = rodar([
        *ctx.comando("ffmpeg"), "-hide_banner", "-benchmark", *entrada, "-i", video, "-an",
        "-c:v", codec, *opcoes, "-f", "null", "-",
    ])
    quadros = re.findall(r"frame=\s*(\d+)", erro)
    if not quadros or not int(quadros[-1]):
        raise Falha("o FFmpeg não converteu nenhum quadro")
    return int(quadros[-1]) / segundos


def gpu2(ctx):
    versao = rodar([*ctx.comando("ffmpeg"), "-version"])[0].split()[2]
    # Os pacotes dos dois sistemas têm sufixos diferentes na mesma versão.
    ctx.ferramenta = "FFmpeg"
    ctx.versao = (re.match(r"n?(\d+\.\d+(?:\.\d+)?)", versao) or [None, versao])[1]
    video = preparar_video(ctx)
    # Um minuto de vídeo acaba em 9 s, pouco para uma medida estável.
    voltas = 5
    ctx.parametros["voltas"] = voltas
    r = {}
    for nome in ("h264", "hevc", "av1"):
        try:
            r[nome] = converter(
                ctx, video,
                ["-hwaccel", "qsv", "-hwaccel_output_format", "qsv",
                 "-stream_loop", voltas - 1],
                f"{nome}_qsv", ["-preset", "medium", "-global_quality", 25],
            )
        except Falha as e:
            ctx.detalhes[f"falha_{nome}"] = str(e)[-400:]
            print(f"  {nome} não funcionou pela GPU")
    if not r:
        raise Falha(f"nenhum formato funcionou pela GPU:\n{ctx.detalhes['falha_h264']}")
    return r


# --- Bateria ---------------------------------------------------------------------------


class TelaLigada:
    """Impede a suspensão e o desligamento da tela enquanto o teste roda."""

    def __enter__(self):
        self.p = None
        if ambiente.WINDOWS:
            # CONTINUOUS | SYSTEM_REQUIRED | DISPLAY_REQUIRED
            ctypes.windll.kernel32.SetThreadExecutionState(0x80000003)
        elif shutil.which("systemd-inhibit"):
            self.p = subprocess.Popen(
                ["systemd-inhibit", "--what=idle:sleep", "--who=benchmark", "--why=medindo",
                 "sleep", "infinity"],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return self

    def __exit__(self, *_):
        if ambiente.WINDOWS:
            ctypes.windll.kernel32.SetThreadExecutionState(0x80000000)
        if self.p:
            self.p.terminate()
            self.p.wait()


def ler_bateria():
    b = ambiente.bateria()
    if not b:
        raise Falha("este PC não informa a carga da bateria")
    return b


def medir_consumo(ctx, processo=None):
    duracao = ctx.duracao or 3600
    ctx.parametros["segundos"] = duracao
    antes, inicio = ler_bateria(), time.monotonic()
    with TelaLigada():
        while (falta := duracao - (time.monotonic() - inicio)) > 0:
            time.sleep(min(30, falta))
            if processo and processo.poll() is not None:
                raise Falha("o player fechou antes do fim")
    horas = (time.monotonic() - inicio) / 3600
    depois = ler_bateria()
    if depois["na_tomada"]:
        raise Falha("o PC foi ligado na tomada durante o teste")
    gasto = antes["mwh"] - depois["mwh"]
    if gasto <= 0:
        raise Falha("a carga da bateria não mudou; aumente a duração")
    ctx.detalhes.setdefault("execucoes", []).append(
        {"mwh_inicio": antes["mwh"], "mwh_fim": depois["mwh"], "horas": round(horas, 3)})
    return {"consumo": gasto / 1000 / horas}


def bat1(ctx):
    ctx.ferramenta, ctx.versao = "sistema", "-"
    return medir_consumo(ctx)


def bat2(ctx):
    mpv = ctx.comando("mpv")
    versao = re.search(r"mpv v?(\d+\.\d+(?:\.\d+)?)", rodar([*mpv, "--version"])[0])
    ctx.ferramenta, ctx.versao = "mpv", versao[1] if versao else ""
    video = preparar_video(ctx)
    p = subprocess.Popen(
        [*mpv, "--no-config", "--fs", "--loop-file=inf", "--mute=yes",
         "--hwdec=auto-safe", "--no-terminal",
         str(video)])
    try:
        time.sleep(15)  # Tempo para abrir e entrar em tela cheia.
        return medir_consumo(ctx, p)
    finally:
        p.terminate()
        p.wait()


def bat4(ctx):
    """Duas etapas: a primeira anota a carga, a segunda calcula a perda."""
    ctx.ferramenta, ctx.versao = "sistema", "-"
    marca = TRABALHO / "suspensao.json"
    b = ler_bateria()
    if not marca.exists():
        TRABALHO.mkdir(exist_ok=True)
        marca.write_text(json.dumps({
            "hora": time.time(), "mwh": b["mwh"], "inicializacao": ambiente.id_inicializacao(),
            "suspenso": ambiente.segundos_suspenso(),
        }))
        print("Carga anotada. Feche a tampa agora, sem ligar na tomada, e rode o mesmo comando\n"
              "daqui a 8 horas, logo depois de abrir a tampa.")
        return None
    inicio = json.loads(marca.read_text())
    horas = (time.time() - inicio["hora"]) / 3600
    if horas < 7:
        raise Falha(f"passaram só {horas:.1f} h das 8 h. Para recomeçar, apague {marca}")
    marca.unlink()
    return perda_suspenso(ctx, inicio, b, horas)


def perda_suspenso(ctx, inicio, b, horas):
    if not ambiente.mesma_inicializacao(inicio["inicializacao"]):
        raise Falha("o PC foi reiniciado ou desligado durante o teste; recomece")
    if b["mwh"] > inicio["mwh"]:
        raise Falha("a bateria carregou durante o teste; recomece")
    if inicio["suspenso"] is not None:
        dormiu = (ambiente.segundos_suspenso() - inicio["suspenso"]) / 3600
        if dormiu < 0.9 * horas:
            raise Falha(f"o PC ficou suspenso só {dormiu:.1f} h de {horas:.1f} h; recomece")
    ctx.detalhes.setdefault("execucoes", []).append(
        {"mwh_inicio": inicio["mwh"], "mwh_fim": b["mwh"], "horas": round(horas, 2)})
    # Normaliza para 8 h, porque ninguém abre a tampa no minuto exato.
    return {"perda": 100 * (inicio["mwh"] - b["mwh"]) / b["total_mwh"] * 8 / horas}


# --- Sistema ------------------------------------------------------------------------------


def sis2(ctx):
    ctx.ferramenta, ctx.versao = "sistema", "-"
    return {"memoria": ambiente.memoria_em_uso_gb()}


# --- Registro dos testes ----------------------------------------------------------------------


@dataclass(frozen=True)
class Teste:
    nome: str
    unidade: str
    maior_melhor: bool
    funcao: object = None  # None: o resultado é digitado com "registrar".
    repeticoes: int = 1
    descartar_primeira: bool = False
    # Cada execução soma um valor aos anteriores, em vez de substituí-los.
    acumula: bool = False
    energia: str = "tomada"  # tomada, bateria ou qualquer
    minutos_ligado: int = 10
    na_media: bool = True
    metricas: tuple = ()


TESTES = {
    "CPU-1": Teste("Geekbench 7", "pontos", True, descartar_primeira=True, acumula=True,
                   metricas=("um_nucleo", "varios_nucleos")),
    "CPU-2": Teste("7-Zip", "MIPS", True, cpu2, 5, True),
    "CPU-3": Teste("Blender, CPU", "amostras/min", True, cpu3, 5, True),
    "CPU-4": Teste("Compilar GitHub CLI", "s", False, cpu4, 5, True),
    "CPU-6": Teste("Carga contínua", "% mantida", True, cpu6, acumula=True),
    "WEB-1": Teste("Speedometer 3.1", "pontos", True, web1, 5, True),
    "GPU-1": Teste("GravityMark, Vulkan", "quadros/s", True, gpu1, 5, True),
    "GPU-2": Teste("Converter vídeo pela GPU", "quadros/s", True, gpu2, 5, True),
    "BAT-1": Teste("Parado, tela ligada", "W", False, bat1, acumula=True, energia="bateria"),
    "BAT-2": Teste("Vídeo em tela cheia", "W", False, bat2, acumula=True, energia="bateria"),
    "BAT-4": Teste("Suspenso por 8 h", "% perdida", False, bat4, acumula=True,
                   energia="bateria", minutos_ligado=0),
    "BAT-5": Teste("Desempenho fora da tomada", "% do valor na tomada", True, web1, 5, True,
                   energia="bateria", metricas=("um_nucleo", "varios_nucleos")),
    "SIS-2": Teste("Memória em repouso", "GB", False, sis2, acumula=True, energia="qualquer",
                   minutos_ligado=5, na_media=False),
}
