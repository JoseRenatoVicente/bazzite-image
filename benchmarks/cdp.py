"""Cliente mínimo do protocolo de depuração do Chrome, só com a biblioteca padrão.

Evita depender do chromedriver, que precisa ter a mesma versão do navegador.
"""

import base64
import json
import os
import shutil
import socket
import struct
import subprocess
import time
import urllib.request


class Pagina:
    def __init__(self, url_ws):
        resto = url_ws.removeprefix("ws://")
        endereco, caminho = resto.split("/", 1)
        host, porta = endereco.rsplit(":", 1)
        self.s = socket.create_connection((host, int(porta)), timeout=60)
        chave = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall(
            f"GET /{caminho} HTTP/1.1\r\nHost: {endereco}\r\nUpgrade: websocket\r\n"
            f"Connection: Upgrade\r\nSec-WebSocket-Key: {chave}\r\n"
            "Sec-WebSocket-Version: 13\r\n\r\n".encode()
        )
        self.f = self.s.makefile("rb")
        if b" 101 " not in self.f.readline():
            raise RuntimeError("o Chrome recusou a conexão de depuração")
        while self.f.readline().strip():
            pass
        self.n = 0

    def _enviar(self, dados, codigo=1):
        mascara = os.urandom(4)
        n = len(dados)
        if n < 126:
            tamanho = bytes([0x80 | n])
        elif n < 65536:
            tamanho = bytes([0x80 | 126]) + struct.pack(">H", n)
        else:
            tamanho = bytes([0x80 | 127]) + struct.pack(">Q", n)
        corpo = bytes(b ^ mascara[i % 4] for i, b in enumerate(dados))
        self.s.sendall(bytes([0x80 | codigo]) + tamanho + mascara + corpo)

    def _receber(self):
        partes = b""
        while True:
            b0, b1 = self.f.read(2)
            n = b1 & 0x7F
            if n == 126:
                n = struct.unpack(">H", self.f.read(2))[0]
            elif n == 127:
                n = struct.unpack(">Q", self.f.read(8))[0]
            dados = self.f.read(n)
            codigo = b0 & 0x0F
            if codigo == 9:
                self._enviar(dados, 10)
            elif codigo == 8:
                raise RuntimeError("o Chrome foi fechado durante o teste")
            elif codigo in (0, 1):
                partes += dados
                if b0 & 0x80:
                    return json.loads(partes)

    def avaliar(self, expressao):
        self.n += 1
        self._enviar(json.dumps({
            "id": self.n, "method": "Runtime.evaluate",
            "params": {"expression": expressao, "returnByValue": True},
        }).encode())
        while True:
            r = self._receber()
            if r.get("id") == self.n:
                return r.get("result", {}).get("result", {}).get("value")


def medir_pagina(chrome, url, expressao, perfil, limite=1800, extras=()):
    """Abre a URL com um perfil novo e espera a expressão devolver um texto."""
    shutil.rmtree(perfil, ignore_errors=True)
    perfil.mkdir(parents=True)
    processo = subprocess.Popen([
        *chrome, f"--user-data-dir={perfil}", "--remote-debugging-port=0", "--no-first-run",
        "--no-default-browser-check", "--disable-extensions", "--start-maximized",
        # Sem isto, o teste quase para quando outra janela cobre o Chrome.
        "--disable-backgrounding-occluded-windows", *extras, url,
    ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        fim = time.monotonic() + limite
        arquivo = perfil / "DevToolsActivePort"
        while not arquivo.exists() or not arquivo.read_text().strip():
            if time.monotonic() > fim or processo.poll() not in (None, 0):
                raise RuntimeError("o Chrome não abriu")
            time.sleep(0.5)
        porta = arquivo.read_text().split()[0]
        # O proxy do sistema não pode ficar no caminho de um endereço local.
        abrir = urllib.request.build_opener(urllib.request.ProxyHandler({})).open
        versao = json.load(abrir(f"http://127.0.0.1:{porta}/json/version"))["Browser"]
        alvo = None
        while not alvo:
            if time.monotonic() > fim:
                raise RuntimeError("a página do teste não abriu")
            alvos = json.load(abrir(f"http://127.0.0.1:{porta}/json/list"))
            alvo = next((a for a in alvos if a["type"] == "page" and a["url"].startswith(
                url.split("?")[0])), None)
            time.sleep(0.5)
        pagina = Pagina(alvo["webSocketDebuggerUrl"])
        try:
            while time.monotonic() < fim:
                if pagina.avaliar("document.visibilityState") == "hidden":
                    raise RuntimeError("a janela do teste foi minimizada; deixe-a visível")
                if valor := pagina.avaliar(expressao):
                    return valor, versao
                time.sleep(5)
        except (OSError, ValueError) as e:
            raise RuntimeError("o Chrome foi fechado durante o teste") from e
        finally:
            pagina.f.close()
            pagina.s.close()
        raise RuntimeError("o teste do navegador passou do tempo limite")
    finally:
        processo.terminate()
        try:
            processo.wait(15)
        except subprocess.TimeoutExpired:
            processo.kill()
            processo.wait()
        # O Chrome ainda pode segurar arquivos do perfil por alguns instantes.
        for _ in range(10):
            shutil.rmtree(perfil, ignore_errors=True)
            if not perfil.exists():
                break
            time.sleep(1)
