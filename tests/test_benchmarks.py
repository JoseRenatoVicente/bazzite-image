import json
import os
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest import mock

BENCH = Path(__file__).resolve().parents[1] / "benchmarks"
sys.path.insert(0, str(BENCH))

import ambiente  # noqa: E402
import bench  # noqa: E402
import resultados  # noqa: E402
import testes  # noqa: E402

AMBIENTE = {
    "maquina_virtual": False, "minutos_ligado": 30, "carga_fundo_pct": 2, "na_tomada": True,
    "modo_energia": "desempenho", "bios": "1.27.1", "modelo": "Latitude 5450",
    "disco": {"modelo": "A", "conexao": "nvme", "criptografado": True},
}
SETE_ZIP = """
7-Zip (z) 25.01 (x64) : Copyright (c) 1999-2025 Igor Pavlov : 2025-08-03
22:      30000   660   4500  29184  |     400000   680   5000  34000
----------------------------------  | ------------------------------
Avr:     30500   655   4550  29800  |     405000   676   5050  34150
Tot:             665   4800  31975
"""


def dados(**extra):
    return {
        "medido_em": "2026-01-01T00:00:00+0000", "ferramenta": "x", "versao": "1",
        "parametros": {}, "condicoes_ignoradas": [], "ambiente": AMBIENTE, "detalhes": {},
    } | extra


class Leitura(unittest.TestCase):
    def test_7zip(self):
        self.assertEqual(
            testes.ler_7zip(SETE_ZIP),
            {"compactar": 29800, "descompactar": 34150, "total": 31975})
        with self.assertRaises(testes.Falha):
            testes.ler_7zip("erro")

    def test_blender(self):
        cena = {"scene": {"label": "monster"}, "stats": {"samples_per_minute": 61.5}}
        self.assertEqual(testes.ler_blender("log\n" + json.dumps([cena])), {"monster": 61.5})
        with self.assertRaises(testes.Falha):
            testes.ler_blender('[{"scene": {"label": "monster"}}]')

    def test_gravitymark_usa_o_ultimo_valor(self):
        self.assertEqual(testes.ler_gravitymark("M: 0:01: FPS: 9.0\nM: 2:49: FPS: 21.7\n"), 21.7)

    def test_hwinfo_ignora_cabecalho_repetido(self):
        cabecalho = ("Date,Time,CPU Package [°C],CPU Package Power [W],"
                     "Core Clocks (avg) [MHz]\n")
        with tempfile.TemporaryDirectory() as pasta:
            arquivo = Path(pasta) / "log.csv"
            arquivo.write_text(
                cabecalho + "1,1,80,20.0,3000\n1,2,90,10.0,2000\n" + cabecalho,
                encoding="cp1252")
            self.assertEqual(testes.resumir_hwinfo(arquivo), {
                "temperatura_media_c": 85, "temperatura_max_c": 90, "consumo_medio_w": 15,
                "frequencia_media_ghz": 2.5})

    def test_sensores_ignoram_volta_do_contador(self):
        amostras = [
            {"hora": h, "c": 70, "ghz": 2, "uj": uj}
            for h, uj in ((0, 0), (5, 75e6), (10, 1e6), (15, 76e6))]
        self.assertEqual(testes.resumir_sensores(amostras)["consumo_medio_w"], 15)

    def test_carga_continua(self):
        self.assertEqual(testes.manutencao([90, 100, 80, 70, 60, 60, 50, 50]), 50)
        with self.assertRaises(testes.Falha):
            testes.manutencao([100, 90])

    def test_modos_de_energia(self):
        for texto, modo in (
            ("performance", "desempenho"), ("power-saver", "economia"),
            ("Current active profile: throughput-performance", "desempenho"),
            ("balanced-performance", "equilibrado"), ("quiet", None),
        ):
            self.assertEqual(ambiente.classificar_modo(texto), modo)


    def test_modo_do_windows_nunca_trocado(self):
        with mock.patch.object(ambiente, "WINDOWS", True):
            for valor, modo in (
                (None, "equilibrado"),
                ("DED574B5-45A0-4F42-8737-46345C09C238", "desempenho"),
            ):
                with mock.patch.object(
                    ambiente, "registro",
                    side_effect=lambda _, nome, v=valor: v if "Overlay" in nome else None,
                ):
                    self.assertEqual(ambiente.modo_energia(False), modo)


class Bateria(unittest.TestCase):
    def criar(self, raiz, nome, **arquivos):
        (raiz / nome).mkdir()
        for k, v in arquivos.items():
            (raiz / nome / k).write_text(str(v))

    def test_energia_e_carga(self):
        for campos in (
            {"energy_now": 40_000_000, "energy_full": 50_000_000},
            {"charge_now": 4_000_000, "charge_full": 5_000_000, "voltage_now": 9_000_000,
             "voltage_min_design": 10_000_000},
        ):
            with tempfile.TemporaryDirectory() as pasta:
                raiz = Path(pasta)
                self.criar(raiz, "AC", type="Mains", online=0)
                self.criar(raiz, "BAT0", type="Battery", **campos)
                self.criar(raiz, "mouse", type="Battery", scope="Device", energy_now=1,
                           energy_full=1)
                self.assertEqual(ambiente.bateria_linux(raiz),
                                 {"mwh": 40000, "total_mwh": 50000, "na_tomada": False})

    def test_perda_normalizada_para_8_horas(self):
        inicio = {"mwh": 50000, "inicializacao": ambiente.id_inicializacao(), "suspenso": None}
        r = testes.perda_suspenso(
            testes.Contexto(), inicio, {"mwh": 45000, "total_mwh": 50000}, 10)
        self.assertAlmostEqual(r["perda"], 8)

    def test_recusa_quando_carregou(self):
        inicio = {"mwh": 40000, "inicializacao": ambiente.id_inicializacao(), "suspenso": None}
        with self.assertRaises(testes.Falha):
            testes.perda_suspenso(
                testes.Contexto(), inicio, {"mwh": 45000, "total_mwh": 50000}, 8)


class Condicoes(unittest.TestCase):
    def test_tomada(self):
        t = testes.TESTES["CPU-2"]
        self.assertEqual(bench.condicoes(t, AMBIENTE), [])
        ruim = AMBIENTE | {"na_tomada": False, "modo_energia": "economia", "minutos_ligado": 1,
                           "maquina_virtual": True, "carga_fundo_pct": 14}
        self.assertEqual(len(bench.condicoes(t, ruim)), 5)

    def test_carga_de_fundo(self):
        self.assertTrue(0 <= ambiente.carga_fundo_pct(0.5) <= 100)

    def test_bateria(self):
        t = testes.TESTES["BAT-1"]
        certo = AMBIENTE | {"na_tomada": False, "modo_energia": "equilibrado"}
        self.assertEqual(bench.condicoes(t, certo), [])
        self.assertEqual(len(bench.condicoes(t, AMBIENTE)), 2)


class Resultados(unittest.TestCase):
    def setUp(self):
        pasta = tempfile.TemporaryDirectory()
        self.addCleanup(pasta.cleanup)
        troca = mock.patch.object(resultados, "PASTA", Path(pasta.name))
        troca.start()
        self.addCleanup(troca.stop)

    def test_descarta_a_primeira(self):
        r = resultados.gravar("windows", "CPU-2", {"total": [10, 100, 102, 98, 100]}, dados())
        self.assertEqual(r["metricas"]["total"]["mediana"], 100)
        self.assertEqual(r["metricas"]["total"]["variacao_pct"], 4)

    def test_acumula_e_recusa_outra_versao(self):
        resultados.gravar("windows", "BAT-1", {"consumo": [4.0]}, dados())
        r = resultados.gravar("windows", "BAT-1", {"consumo": [5.0]}, dados())
        self.assertEqual(r["metricas"]["consumo"]["valores"], [4.0, 5.0])
        with self.assertRaises(testes.Falha):
            resultados.gravar("windows", "BAT-1", {"consumo": [5.0]}, dados(versao="2"))
        r = resultados.gravar("windows", "BAT-1", {"consumo": [6.0]}, dados(versao="2"), True)
        self.assertEqual(r["metricas"]["consumo"]["valores"], [6.0])

    def test_comparacao(self):
        resultados.gravar("windows", "CPU-2", {"total": [100] * 5}, dados())
        resultados.gravar("fedora", "CPU-2", {"total": [110] * 5}, dados())
        resultados.gravar("windows", "CPU-4", {"tempo": [100] * 5}, dados())
        resultados.gravar("fedora", "CPU-4", {"tempo": [80] * 5}, dados())
        resultados.gravar("windows", "WEB-1", {"pontos": [30] * 5}, dados())
        resultados.gravar("fedora", "WEB-1", {"pontos": [30, 29, 30, 31, 30]}, dados())
        resultados.gravar("windows", "GPU-1", {"quadros": [20] * 5}, dados())
        resultados.gravar("fedora", "GPU-1", {"quadros": [20] * 5}, dados(versao="2"))
        texto = resultados.comparar("fedora")
        self.assertIn("| 110.0 | melhor |", texto)
        self.assertIn("| 125.0 | melhor |", texto)
        self.assertIn("| empate |", texto)
        self.assertIn("| Processador | 117.3 | 2 |", texto)
        self.assertIn("versao diferente", texto)
        self.assertIn("falta medir", texto)

    def test_disco_externo_gera_aviso(self):
        externo = AMBIENTE | {"disco": {"modelo": "B", "conexao": "usb", "criptografado": True}}
        for teste, metrica in (("BAT-1", "consumo"), ("CPU-2", "total")):
            resultados.gravar("windows", teste, {metrica: [4.0] * 5}, dados())
            resultados.gravar("externo", teste, {metrica: [4.0] * 5}, dados(ambiente=externo))
        texto = resultados.comparar("externo")
        self.assertEqual(texto.count("discos diferentes"), 1)

    def test_fora_das_regras_nao_entra(self):
        resultados.gravar("windows", "CPU-2", {"total": [100] * 5}, dados())
        resultados.gravar(
            "fedora", "CPU-2", {"total": [100] * 5}, dados(condicoes_ignoradas=["fora da tomada"]))
        self.assertIn("medido fora das regras (distro)", resultados.comparar("fedora"))

    def test_fora_da_tomada_vira_porcentagem(self):
        resultados.gravar("windows", "WEB-1", {"pontos": [40] * 5}, dados())
        self.assertEqual(
            bench.porcentagem_da_tomada("windows", {"pontos": [30, 20]}, dados()),
            {"navegador": [75, 50]})

    def test_nome_windows_so_no_windows(self):
        with mock.patch.object(ambiente, "WINDOWS", False), self.assertRaises(testes.Falha):
            bench.conferir_sistema("windows")
        with mock.patch.object(ambiente, "WINDOWS", True), self.assertRaises(testes.Falha):
            bench.conferir_sistema("fedora")


class Privacidade(unittest.TestCase):
    def test_smartctl_sem_numero_de_serie(self):
        saida = json.dumps({
            "serial_number": "SEGREDO", "smart_status": {"passed": True},
            "temperature": {"current": 40},
            "nvme_smart_health_information_log": {"percentage_used": 3}})
        with mock.patch.object(ambiente.subprocess, "run", return_value=mock.Mock(stdout=saida)):
            self.assertEqual(
                ambiente.saude_disco("/dev/x"),
                {"aprovado": True, "temperatura_c": 40, "desgaste_pct": 3})


class PaginaFalsa(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(
            b"<div id=result-number></div><script>setTimeout(() => document"
            b".getElementById('result-number').textContent = '31.4', 1500)</script>")

    def log_message(self, *_):
        pass


@unittest.skipUnless(os.environ.get("BENCH_CHROME"), "defina BENCH_CHROME para abrir o Chrome")
class Navegador(unittest.TestCase):
    def test_le_a_pontuacao(self):
        servidor = HTTPServer(("127.0.0.1", 0), PaginaFalsa)
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        self.addCleanup(servidor.server_close)
        self.addCleanup(servidor.shutdown)
        ctx = testes.Contexto(
            ferramentas={"chrome": os.environ["BENCH_CHROME"]},
            url=f"http://127.0.0.1:{servidor.server_port}/?startAutomatically",
            extras_chrome=("--headless=new", "--no-sandbox"))
        self.assertEqual(testes.web1(ctx), {"pontos": 31.4})
        self.assertRegex(ctx.versao, r"\d+\.")


if __name__ == "__main__":
    unittest.main()
