"""Offline projector tests with invented syllables and a synthetic vocal clock."""
import random
from types import SimpleNamespace
from unittest import TestCase,main
from unittest.mock import patch

import passages as p


def fixture(seed=17,repeated=False):
    rng=random.Random(seed)
    def phrase():
        return ' '.join(''.join(rng.sample('bdfhkmpnrtlgs',6)) for _ in range(5))
    chorus=phrase()
    return p.timing.reference([dict(text=chorus if repeated else phrase(),start=3+4*j)
                               for j in range(21)])


def observation(words,skip=()):
    return [p.indic.Burst(w.key,w.t+.08,w.end+.08,.93) for w in words if w.line not in skip]


class PassageChecks(TestCase):
    def fit(self,lines,words,observed,silent=False):
        voice=p.timing.Activity([0. if silent else 1.]*900)
        return p.passages(lines,words,observed,{},voice,90)

    def test_independent_evidence_only(self):
        lines,words=fixture()
        result=self.fit(lines,words,observation(words,skip={6,7,12}))
        self.assertIsNotNone(result)
        self.assertFalse(result['approved'])
        self.assertEqual(result['reason'],'stage-passages')
        self.assertTrue(all(w['confidence']<.75 and w['timing']!='anchor' for w in result['words']))
        self.assertEqual({row['sourceIndex'] for row in result['lines']},set(range(21))-{6,7,12})
        self.assertAlmostEqual(result['evidence']['offset'],.08,2)

    def test_wrong_edition_silence_or_one_chorus(self):
        lines,words=fixture()
        self.assertIsNone(self.fit(lines,words,observation(fixture(seed=23)[1])))
        self.assertIsNone(self.fit(lines,words,observation(words),silent=True))
        self.assertIsNone(self.fit(lines,words,observation(words,skip=range(5,21))))
        lines,words=fixture(repeated=True)
        self.assertIsNone(self.fit(lines,words,observation(words)))

    def test_word_measurement_cannot_authorize_a_new_anchor(self):
        lines,words=fixture()
        report=self.fit(lines,words,observation(words))
        first=report['words'][0]
        before=dict(first)
        changes={0:(first['start']+.12,first['end'],.8,.9,4,.9),
                 1:(first['start']+9,first['end']+9,.9,.9,4,.9)}
        second=dict(report['words'][1])
        with patch.object(p.sung_words,'align',return_value=changes):
            p.refine_onsets(report,SimpleNamespace(),'english',90)
        self.assertEqual(report['evidence']['measuredWords'],1)
        self.assertGreater(first['start'],before['start'])
        self.assertEqual(report['lines'][0]['start'],first['start'])
        self.assertEqual(second['start'],report['words'][1]['start'])
        self.assertEqual(first['confidence'],before['confidence'])
        self.assertFalse(report['approved'])


if __name__=='__main__':main()
