"""Record candidate *positions* for the fictional benchmark, with no changes to scores."""
import json
import sys
from pathlib import Path
import argparse

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'scripts'))
import pretrained_search as worker
from attachment_intent import Plan


class NoIntent:
    """Restore the unmodified draft and the original worker's candidate policy."""
    def plan(self, query, eligible, now):
        return Plan(query, [], [])


class ObservedSearch(worker.LiveSearch):
    def index(self, docs):
        self.positions = {d["id"]: i for i, d in enumerate(docs)}
        self.lookup = {}
        result = super().index(docs)
        if self.disable_intent:
            self.intent = NoIntent()
        for chunk in self.chunks:
            if chunk.text in self.lookup and self.lookup[chunk.text] != chunk.file_id:
                raise ValueError("Cannot trace duplicate passages across documents")
            self.lookup[chunk.text] = chunk.file_id
        self.pool = []
        predict = self.reranker.predict

        def tapped(pairs, **kwargs):
            self.pool = list(dict.fromkeys(self.lookup[t] for _, t in pairs))
            return predict(pairs, **kwargs)

        self.reranker.predict = tapped
        return result

    def rank(self, request):
        self.pool = []
        results = super().rank(request)
        with (options.cache / 'pools.jsonl').open('a') as f:
            print(json.dumps([self.positions[k] for k in self.pool]), file=f)
        return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", required=True, type=Path)
    parser.add_argument("--cache", required=True, type=Path)
    options = parser.parse_args()
    config = json.loads(options.config.read_text())
    ObservedSearch.disable_intent = config.get("disable_intent", False)
    worker.LiveSearch = ObservedSearch
    worker.serve(config, options.cache)
