"""Score paired search runs by exact target identity. Never print the queries."""
from statistics import median
from math import ceil


def score(pairs, targets):
    if not pairs or len(pairs) != len(targets):
        raise ValueError("Every trial pair needs one target")
    for a, b in pairs:
        if a['prepared'] or not b['prepared']:
            raise ValueError("Expected original then prepared")
        for trial in (a, b):
            for name, cap in (("nativeIDs", 10), ("mlIDs", 3)):
                hits = trial[name]
                if len(hits) != len(set(hits)) or len(hits) > cap:
                    raise ValueError("Invalid ranking")
            if not 0 <= trial["nativeMs"] <= trial["totalMs"]:
                raise ValueError("Invalid timing")
    def stage(i, name):
        ranks = [trial[i][name] for trial in pairs]
        return {f"top{k}": sum(t in row[:k] for t, row in zip(targets, ranks, strict=True))
                for k in (1, 3)}
    def timing(i, name):
        values = sorted(trial[i][name] for trial in pairs)
        return dict(median=round(median(values), 2), p95=round(values[ceil(len(values)*.95)-1], 2))
    result = {"queries": len(targets), "distinct_targets": len(set(targets))}
    for i, mode in enumerate(("original", "prepared")):
        result[mode] = dict(standard=stage(i, "nativeIDs"), pretrained=stage(i, "mlIDs"),
                            native_ms=timing(i, "nativeMs"), full_ms=timing(i, "totalMs"))
    for key in ("nativeIDs", "mlIDs"):
        result["identical_" + key] = sum(a[key] == b[key] for a, b in pairs)
    for k in (1, 3):
        moves = [(t in a["nativeIDs"][:k], t in a["mlIDs"][:k])
                 for t, (a, _) in zip(targets, pairs, strict=True)]
        result[f"top{k}_gained"] = moves.count((False, True))
        result[f"top{k}_lost"] = moves.count((True, False))
    return result
