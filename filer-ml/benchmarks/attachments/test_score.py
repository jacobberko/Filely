import unittest

from score import score


def trial(prepared, native, ml, millis=5):
    return {"prepared": prepared, "nativeIDs": native, "mlIDs": ml,
            "nativeMs": millis / 2, "totalMs": millis}


class Scores(unittest.TestCase):
    def test_paired_hits_and_misses(self):
        pairs = [[trial(False, [3, 4, 5, 1], [5, 1]), trial(True, [3, 4, 5, 1], [5, 1])],
                 [trial(False, [2], [], 15), trial(True, [2], [3], 7)]]
        result = score(pairs, [1, 2])
        self.assertEqual(result["original"]["standard"], {"top1": 1, "top3": 1})
        self.assertEqual(result["original"]["pretrained"], {"top1": 0, "top3": 1})
        self.assertEqual(result["top3_gained"], 1)
        self.assertEqual(result["top3_lost"], 1)
        self.assertEqual(result["identical_mlIDs"], 1)
        self.assertEqual(result["original"]["full_ms"], {"median": 10, "p95": 15})

    def test_check_alignment(self):
        a, b = trial(False, [], []), trial(True, [], [])
        for pairs, labels in (([], []), ([[a, b]], []), ([[b, a]], [1]),
                              ([[a, trial(True, [], [2, 2])]], [1])):
            with self.assertRaises(ValueError):
                score(pairs, labels)


if __name__ == "__main__":
    unittest.main()
