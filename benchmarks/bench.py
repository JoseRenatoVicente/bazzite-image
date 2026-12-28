#!/usr/bin/env python3
"""Mede e compara o desempenho do Windows e de distros Linux no mesmo PC.

O script não instala programas nem muda configurações do sistema.
"""

import argparse
import json
import re
import sys
import time
from pathlib import Path

import ambiente
import resultados
from testes import AQUI, SPEEDOMETER, TESTES, Contexto, Falha


# Um sistema parado fica bem abaixo disso; um emulador ou um backup, acima.
CARGA_MAXIMA_PCT = 8


def condicoes(t, amb):
    """Regras do README que não estão sendo cumpridas agora."""
    problemas = []
    if amb["maquina_virtual"]:
        problemas.append("rodando em máquina virtual")
    if amb["minutos_ligado"] < t.minutos_ligado:
        problemas.append(f"PC ligado há menos de {t.minutos_ligado} min")
    # No BAT-4 o PC acabou de acordar, e a carga só é lida depois do teste.
    if t.minutos_ligado and amb["carga_fundo_pct"] > CARGA_MAXIMA_PCT:
        problemas.append(f"outros programas usam {amb['carga_fundo_pct']}% do processador")
    if t.energia == "qualquer":
        return problemas
    na_tomada = amb["na_tomada"]
    if t.energia == "tomada" and na_tomada is False:
        problemas.append("fora da tomada")
    if t.energia == "bateria" and na_tomada is not False:
        problemas.append("na tomada ou sem bateria")
    esperado = "desempenho" if t.energia == "tomada" else "equilibrado"
    if amb["modo_energia"] != esperado:
        atual = amb["modo_energia"] or "desconhecido"
        problemas.append(f"modo de energia {atual}, e o teste pede {esperado}")
    return problemas


def nome_sistema(texto):
    if not re.fullmatch(r"[a-z0-9][a-z0-9._-]*", texto):
        raise argparse.ArgumentTypeError("use só letras minúsculas, números, ponto e hífen")
    return texto


def carregar_ferramentas():
    arquivo = AQUI / "ferramentas.json"
    try:
        return json.loads(arquivo.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except ValueError as e:
        raise Falha(f"{arquivo} tem um erro: {e}") from e


def porcentagem_da_tomada(sistema, valores, dados):
    """BAT-5: troca os pontos medidos na bateria pela % do valor na tomada."""
    r = {}
    for nome, lista in valores.items():
        origem, metrica = ("WEB-1", "pontos") if nome == "pontos" else ("CPU-1", nome)
        tomada = resultados.carregar(sistema, origem)
        if not tomada or metrica not in tomada.get("metricas", {}):
            raise Falha(f"rode o {origem} na tomada antes do BAT-5")
        if tomada["versao"] != dados["versao"]:
            raise Falha(f"o {origem} na tomada usou outra versão ({tomada['versao']})")
        mediana = tomada["metricas"][metrica]["mediana"]
        r["navegador" if nome == "pontos" else nome] = [100 * v / mediana for v in lista]
    return r


def conferir_sistema(sistema):
    if ambiente.WINDOWS != (sistema == resultados.BASE):
        raise Falha("o nome 'windows' é da base e só vale para medições feitas no Windows")


def verificar(teste, args):
    print("Lendo o estado do PC...")
    amb = ambiente.coletar()
    problemas = condicoes(TESTES[teste], amb)
    if problemas and not args.ignorar_condicoes:
        raise Falha(
            "o PC não está nas condições do teste:\n  - " + "\n  - ".join(problemas)
            + "\nCorrija ou use --ignorar-condicoes, que deixa o resultado fora da comparação.")
    return amb, problemas


def salvar(args, teste, valores, ctx, amb, problemas):
    dados = {
        "medido_em": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "ferramenta": ctx.ferramenta, "versao": ctx.versao, "parametros": ctx.parametros,
        "condicoes_ignoradas": problemas, "ambiente": amb, "detalhes": ctx.detalhes,
    }
    if teste == "BAT-5":
        valores = porcentagem_da_tomada(args.sistema, valores, dados)
        # Navegador e Geekbench entram no mesmo arquivo, cada um com a sua versão.
        dados["parametros"] = {"versoes": {ctx.ferramenta: ctx.versao}}
        dados["versao"] = "-"
        anterior = resultados.carregar(args.sistema, teste)
        if anterior and not anterior.get("nao_roda") and not args.refazer:
            dados["parametros"]["versoes"] = (
                anterior["parametros"]["versoes"] | dados["parametros"]["versoes"])
            dados["condicoes_ignoradas"] = sorted(
                {*problemas, *anterior["condicoes_ignoradas"]})
            valores = {m: v["valores"] for m, v in anterior["metricas"].items()} | valores
    r = resultados.gravar(args.sistema, teste, valores, dados, args.refazer)
    unidade = TESTES[teste].unidade
    for nome, m in r["metricas"].items():
        print(f"  {nome}: {m['mediana']:g} {unidade} "
              f"(variação {m['variacao_pct']}%, {len(m['valores'])} medições)")
        if m["variacao_pct"] > 5:
            print("  A variação passou de 5%: feche outros programas e repita com --refazer.")
    print(f"Gravado em {resultados.caminho(args.sistema, teste)}")


def cmd_rodar(args):
    conferir_sistema(args.sistema)
    for teste in args.testes:
        t = TESTES[teste]
        print(f"\n== {teste}: {t.nome}")
        if not t.funcao:
            raise Falha(f"{teste} é digitado à mão: use 'registrar' (veja o README)")
        amb, problemas = verificar(teste, args)
        ctx = Contexto(
            ferramentas=carregar_ferramentas(), video=args.video, duracao=args.duracao,
            hwinfo=args.hwinfo, url=args.url, extras_chrome=tuple(args.chrome_extra))
        if args.url != SPEEDOMETER:
            problemas.append("outra página no lugar do Speedometer")
        if args.duracao:
            problemas.append("duração diferente da padrão")
        repeticoes = args.repeticoes or t.repeticoes
        if repeticoes < t.repeticoes:
            problemas.append("menos repetições que o padrão")
        valores = {}
        for n in range(repeticoes):
            medidas = t.funcao(ctx)
            if medidas is None:  # Primeira etapa do BAT-4.
                return
            print(f"  {n + 1}/{repeticoes}: "
                  + ", ".join(f"{k} {v:.4g}" for k, v in medidas.items()))
            for k, v in medidas.items():
                valores.setdefault(k, []).append(v)
        if incompletas := [k for k, v in valores.items() if len(v) != repeticoes]:
            raise Falha(f"{', '.join(incompletas)} falhou em parte das repetições; rode de novo")
        salvar(args, teste, valores, ctx, amb, problemas)


def cmd_registrar(args):
    conferir_sistema(args.sistema)
    t = TESTES[args.teste]
    if not t.metricas:
        raise Falha(f"{args.teste} é automático: use 'rodar'")
    valores = {}
    for item in args.valores:
        nome, _, valor = item.partition("=")
        if nome not in t.metricas:
            raise Falha(f"'{nome}' não existe em {args.teste}; use {', '.join(t.metricas)}")
        try:
            valores[nome] = [float(valor)]
        except ValueError as e:
            raise Falha(f"'{item}' precisa ser no formato {nome}=1234") from e
        if valores[nome][0] <= 0:
            raise Falha(f"{nome} precisa ser maior que zero")
    if faltam := [m for m in t.metricas if m not in valores]:
        raise Falha(f"faltou informar {', '.join(faltam)}")
    amb, problemas = verificar(args.teste, args)
    ctx = Contexto(ferramenta="Geekbench", versao=args.versao)
    salvar(args, args.teste, valores, ctx, amb, problemas)


def cmd_nao_roda(args):
    conferir_sistema(args.sistema)
    resultados.escrever(args.sistema, args.teste, {
        "teste": args.teste, "sistema": args.sistema, "nao_roda": True, "motivo": args.motivo,
        "medido_em": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "ambiente": ambiente.coletar(),
    })
    print("Registrado como 'não roda'.")


def cmd_ambiente(_):
    amb = ambiente.coletar()
    print(json.dumps(amb, ensure_ascii=False, indent=2))


def cmd_listar(args):
    for teste, t in TESTES.items():
        feito = ""
        if args.sistema:
            r = resultados.carregar(args.sistema, teste)
            feito = " " if not r else "x"
            feito = f"[{feito}] "
        print(f"{feito}{teste:6} {t.nome} ({t.unidade}, na energia: {t.energia})")


def cmd_comparar(args):
    sistemas = args.sistemas or [
        s for s in resultados.sistemas_medidos() if s != resultados.BASE]
    if not sistemas:
        raise Falha("ainda não há resultados de nenhuma distro")
    texto = "# Resultados\n\nO Windows vale 100. Acima de 100, a distro foi melhor.\n\n"
    texto += "\n".join(resultados.comparar(s) for s in sistemas)
    if args.saida:
        args.saida.write_text(texto, encoding="utf-8", newline="\n")
        print(f"Gravado em {args.saida}")
    else:
        print(texto)


def montar_argumentos():
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(required=True, metavar="comando")

    def comum(c):
        c.add_argument("--sistema", required=True, type=nome_sistema,
                       help="windows, bazzite-image, fedora-kde...")

    def medicao(c):
        comum(c)
        c.add_argument("--refazer", action="store_true", help="apaga as medições anteriores")
        c.add_argument("--ignorar-condicoes", action="store_true",
                       help="mede mesmo fora das regras; o resultado não entra na comparação")

    c = sub.add_parser("rodar", help="roda um ou mais testes")
    medicao(c)
    automaticos = [k for k, t in TESTES.items() if t.funcao]
    c.add_argument("testes", nargs="+", choices=automaticos, metavar="teste")
    c.add_argument("--repeticoes", type=int)
    c.add_argument("--duracao", type=int, help="segundos, para CPU-6, BAT-1 e BAT-2")
    c.add_argument("--video", type=Path, help="vídeo copiado do outro sistema")
    c.add_argument("--hwinfo", type=Path, help="CSV do HWiNFO, para o CPU-6 no Windows")
    c.add_argument("--url", default=SPEEDOMETER, help=argparse.SUPPRESS)
    c.add_argument("--chrome-extra", action="append", default=[], help=argparse.SUPPRESS)
    c.set_defaults(funcao=cmd_rodar)

    c = sub.add_parser("registrar", help="grava um resultado lido na tela (CPU-1 e BAT-5)")
    medicao(c)
    c.add_argument("teste", choices=[k for k, t in TESTES.items() if t.metricas])
    c.add_argument("valores", nargs="+", metavar="medida=valor")
    c.add_argument("--versao", required=True, help="versão do Geekbench")
    c.set_defaults(funcao=cmd_registrar)

    c = sub.add_parser("nao-roda", help="anota que um teste não funciona no sistema")
    comum(c)
    c.add_argument("teste", choices=list(TESTES))
    c.add_argument("--motivo", required=True)
    c.set_defaults(funcao=cmd_nao_roda)

    c = sub.add_parser("ambiente", help="mostra o que será registrado sobre o PC")
    c.set_defaults(funcao=cmd_ambiente)

    c = sub.add_parser("listar", help="lista os testes e o que já foi medido")
    c.add_argument("--sistema", type=nome_sistema)
    c.set_defaults(funcao=cmd_listar)

    c = sub.add_parser("comparar", help="compara as distros com o Windows")
    c.add_argument("sistemas", nargs="*", type=nome_sistema)
    c.add_argument("--saida", type=Path)
    c.set_defaults(funcao=cmd_comparar)
    return p


def main():
    if sys.version_info < (3, 11):
        sys.exit("É preciso Python 3.11 ou mais novo.")
    for fluxo in (sys.stdout, sys.stderr):
        fluxo.reconfigure(encoding="utf-8", errors="replace", line_buffering=True)
    args = montar_argumentos().parse_args()
    try:
        args.funcao(args)
    except (Falha, RuntimeError) as e:
        sys.exit(f"Erro: {e}")
    except KeyboardInterrupt:
        sys.exit("Interrompido. Nada foi gravado.")


if __name__ == "__main__":
    main()
