"""Grava os resultados e compara cada sistema com o Windows."""

import json
import math
import statistics
from pathlib import Path

from testes import TESTES, Falha

PASTA = Path(__file__).resolve().parent / "resultados"
BASE = "windows"
CATEGORIAS = {
    "CPU": "Processador", "WEB": "Navegador", "GPU": "Vídeo e gráficos", "BAT": "Bateria",
    "SIS": "Sistema",
}


def caminho(sistema, teste):
    return PASTA / sistema / f"{teste}.json"


def carregar(sistema, teste):
    try:
        return json.loads(caminho(sistema, teste).read_text(encoding="utf-8"))
    except FileNotFoundError:
        return None


def resumir(valores, descartar):
    """Mediana e variação, sem a primeira repetição quando sobram ao menos 2."""
    usados = valores[1:] if descartar and len(valores) >= 3 else valores
    mediana = statistics.median(usados)
    return {
        "valores": [round(v, 3) for v in valores],
        "mediana": round(mediana, 3),
        "variacao_pct": round(100 * (max(usados) - min(usados)) / mediana, 1) if mediana else 0,
    }


def gravar(sistema, teste, valores, dados, refazer=False):
    """valores: {métrica: [repetições]}. dados: ferramenta, versão, ambiente etc."""
    t = TESTES[teste]
    anterior = None if refazer else carregar(sistema, teste)
    if anterior and anterior.get("nao_roda"):
        anterior = None
    metricas = {}
    if anterior and t.acumula:
        for campo in ("ferramenta", "versao", "parametros"):
            if anterior[campo] != dados[campo]:
                raise Falha(
                    f"{campo} mudou desde a última medição ({anterior[campo]} para "
                    f"{dados[campo]}). Use --refazer para começar de novo."
                )
        if anterior["ambiente"].get("bios") != dados["ambiente"].get("bios"):
            raise Falha("a BIOS mudou desde a última medição. Use --refazer.")
        valores = {
            m: anterior["metricas"].get(m, {}).get("valores", []) + v for m, v in valores.items()
        }
        antigas = anterior["detalhes"].get("execucoes", [])
        if antigas:
            dados["detalhes"]["execucoes"] = antigas + dados["detalhes"].get("execucoes", [])
        dados["condicoes_ignoradas"] = sorted(
            {*anterior["condicoes_ignoradas"], *dados["condicoes_ignoradas"]})
        metricas = anterior["metricas"]
    metricas |= {m: resumir(v, t.descartar_primeira) for m, v in valores.items()}
    registro = {"teste": teste, "sistema": sistema, "unidade": t.unidade} | dados | {
        "metricas": metricas}
    escrever(sistema, teste, registro)
    return registro


def escrever(sistema, teste, registro):
    destino = caminho(sistema, teste)
    destino.parent.mkdir(parents=True, exist_ok=True)
    destino.write_text(
        json.dumps(registro, ensure_ascii=False, indent=2) + "\n", encoding="utf-8", newline="\n")


# --- Comparação ------------------------------------------------------------------


def indice(base, outro, maior_melhor):
    """100 é igual ao Windows; acima de 100, melhor que ele."""
    return 100 * (outro / base if maior_melhor else base / outro)


def media_geometrica(valores):
    return math.exp(statistics.fmean(math.log(v) for v in valores))


def impedimento(teste, base, outro):
    """Motivo para o resultado não poder ser comparado, ou None."""
    for r, quem in ((base, "Windows"), (outro, "distro")):
        if r is None:
            return f"falta medir ({quem})"
        if r.get("nao_roda"):
            return f"não roda ({quem}): {r['motivo']}"
    for campo in ("versao", "parametros"):
        if base[campo] != outro[campo]:
            return f"{campo} diferente: {base[campo]} e {outro[campo]}"
    for r, quem in ((base, "Windows"), (outro, "distro")):
        if r["condicoes_ignoradas"]:
            return f"medido fora das regras ({quem}): {'; '.join(r['condicoes_ignoradas'])}"
    return None


def avisos(base, outro):
    a, b = base["ambiente"], outro["ambiente"]
    lista = []
    for campo, nome in (("modelo", "modelo do PC"), ("bios", "BIOS")):
        if a.get(campo) != b.get(campo):
            lista.append(f"{nome} diferente ({a.get(campo)} e {b.get(campo)})")
    if a["disco"].get("modelo") != b["disco"].get("modelo"):
        if outro["teste"] == "CPU-4":
            lista.append("CPU-4 usou discos diferentes, o que pode afetar o tempo")
        if outro["teste"].startswith("BAT") and "usb" in (
                a["disco"].get("conexao"), b["disco"].get("conexao")):
            lista.append("bateria aproximada: um dos sistemas usou disco externo")
    if a["disco"].get("criptografado") != b["disco"].get("criptografado"):
        lista.append("só um dos sistemas estava com o disco criptografado")
    for r in (base, outro):
        for nome, m in r["metricas"].items():
            if m["variacao_pct"] > 5:
                lista.append(f"{r['teste']} {nome} variou {m['variacao_pct']}% em "
                             f"{r['sistema']}; convém repetir")
    return lista


def comparar(sistema):
    """Relatório em Markdown de um sistema contra o Windows."""
    linhas = [f"## {sistema} x Windows", "",
              "| Teste | Medida | Windows | " + sistema + " | Windows = 100 | Resultado |",
              "|---|---|---|---|---|---|"]
    por_categoria, fora, notas = {}, [], []
    for teste, t in TESTES.items():
        base, outro = carregar(BASE, teste), carregar(sistema, teste)
        if motivo := impedimento(teste, base, outro):
            fora.append(f"- **{teste}** {t.nome}: {motivo}")
            continue
        notas += avisos(base, outro)
        indices = []
        for nome, m in outro["metricas"].items():
            b = base["metricas"].get(nome)
            if not b or not b["mediana"] or not m["mediana"]:
                fora.append(f"- **{teste}** {nome}: sem valor nos dois sistemas")
                continue
            i = indice(b["mediana"], m["mediana"], t.maior_melhor)
            indices.append(i)
            if not t.na_media:
                texto = "informativo"
            elif abs(i - 100) <= max(b["variacao_pct"], m["variacao_pct"]):
                texto = "empate"
            else:
                texto = "melhor" if i > 100 else "pior"
            linhas.append(
                f"| {teste} {t.nome} | {nome} ({t.unidade}) | {b['mediana']:g} | "
                f"{m['mediana']:g} | {i:.1f} | {texto} |")
        for nome in base["metricas"].keys() - outro["metricas"].keys():
            fora.append(f"- **{teste}** {nome}: não medido em {sistema}")
        if indices and t.na_media:
            por_categoria.setdefault(teste.split("-")[0], []).append(media_geometrica(indices))
    if por_categoria:
        linhas += ["", "| Categoria | Média geométrica | Testes |", "|---|---|---|"]
        linhas += [f"| {CATEGORIAS[c]} | {media_geometrica(v):.1f} | {len(v)} |"
                   for c, v in por_categoria.items()]
    if fora:
        linhas += ["", "**Fora da comparação**", "", *fora]
    if notas:
        linhas += ["", "**Atenção**", "", *(f"- {n}" for n in dict.fromkeys(notas))]
    return "\n".join(linhas) + "\n"


def sistemas_medidos():
    return sorted(p.name for p in PASTA.glob("*") if p.is_dir()) if PASTA.exists() else []
