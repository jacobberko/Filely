"""Local attachment cues. No account, sender, user-specific terms or training labels."""
from dataclasses import dataclass
import math
import re
import unicodedata

CUE = re.compile(r"\b(?:attach(?:ed|ing|ments?)?|enclos(?:e|ing|ed)|includ(?:ed|ing)|send(?:ing)?|shar(?:e|ing)|here(?:'s| is| are))\b")
ROLES = {
    'resume': r'\b(?:resume|cv|curriculum vitae)\b',
    'transcript': r'\btranscripts?\b',
    'offer': r'\b(?:job |employment |internship )?offer (?:letter|document|package)\b',
    'cover': r'\bcover letter\b',
    'invoice': r'\binvoices?\b',
    'receipt': r'\breceipts?\b',
}
# File modification time can be a hint about what the user just prepared.
# Only common attachment formats participate in this extra candidate channel.
SHAREABLE = frozenset('pdf doc docx ppt pptx xls xlsx rtf txt csv zip pages numbers keynote jpg jpeg png heic ipynb'.split())
GUIDE = re.compile(r'\b(?:example|template|tutorial|sample|guide|checklist|instructions|tips|rubric)\b')


def normalize(text):
    text = re.sub(r'(?<=[a-z])(?=[A-Z])', ' ', text)
    return ''.join(c for c in unicodedata.normalize('NFKD', text.casefold())
                   if not unicodedata.combining(c)).replace('_', ' ').replace('’', "'")


def focus(raw):
    """Prefer the sentence describing an attachment over surrounding boilerplate."""
    raw = raw.strip()
    subject = ''
    if raw.lower().startswith('subject:'):
        first, _, raw = raw.partition('\n')
        subject = re.sub(r'^(?:(?:re|fw|fwd):\s*)+', '', first[8:].strip(), flags=re.I)
    sentences = [s.strip() for s in re.split(r'(?<=[.!?])\s+|\n+', raw) if s.strip()]
    cues = [s for s in sentences if CUE.search(normalize(s))]
    selected = ' '.join(cues[:2]) if cues else raw
    if len(selected.split()) < 5 and not subject:
        selected = raw
    # Keep explicit role evidence local to the attachment sentence or subject.
    roles = set()
    for part in (cues or ([raw] if len(raw.split()) <= 16 else [])):
        value = normalize(part)
        for key, pattern in ROLES.items():
            match = re.search(pattern, value)
            if match and not re.search(r"\b(?:not|without|except|instead of|excluding|no) (?:the |my |a )?$", value[:match.start()]):
                roles.add(key)
    topic = {key for key, pattern in ROLES.items() if re.search(pattern, normalize(subject))}
    if roles and topic - roles:
        subject = ''
    if not roles:
        roles = topic
    combined = ' '.join(x for x in (subject, selected) if x).strip()
    return combined or raw, roles


def terms(value):
    return set(re.findall(r'[a-z0-9]{3,}', normalize(value))) - set(
        'and the this that from has for have will can her our you are here please send attached sending file document thanks thank with his your their was pdf'.split())


@dataclass(frozen=True)
class Plan:
    query: str
    reserves: list
    promote: list

    def order(self, ranked):
        ranking = list(dict.fromkeys(ranked))
        # Prefer at most two reserved suggestions. Always leave a semantic slot.
        anchors = [fid for fid in self.promote if fid in ranking][:2]
        return list(dict.fromkeys(anchors + ranking))[:3]


class AttachmentIndex:
    def __init__(self, docs):
        self.dates = {}
        self.roles = {key: {} for key in ROLES}
        self.names = {}
        self.portable = set()
        self.evidence = {}
        for d in docs:
            fid = d['id']
            name = d.get('name', '').rsplit('.', 1)[0]
            title = normalize(name)
            ext = d.get('extension', '').lower().lstrip('.')
            self.names[fid] = title
            if ext not in SHAREABLE:
                continue
            if ext in {'pdf', 'docx', 'doc'}:
                self.portable.add(fid)
            stamp = d.get('modified_at')
            text = normalize(d.get('text', '')[:6000])
            if isinstance(stamp, (int, float)) and math.isfinite(stamp) and stamp > 0:
                self.dates[fid] = stamp
                self.evidence[fid] = terms(title + ' ' + text)
            if GUIDE.search(title):
                continue
            for role, pattern in ROLES.items():
                strength = 0
                if re.search(pattern, title):
                    strength = 2
                if role == 'offer' and re.search(r'\boffer\b', title):
                    strength = 2
                    if 'employment' in text and ('salary' in text or 'compensation' in text):
                        strength = 3
                if role == 'transcript' and strength and 'grade' in text and 'credits' in text:
                    strength = 3
                if role == 'resume' and re.search(r'\beducation\b', text[:850]) and re.search(r'\bexperience\b', text):
                    if re.search(r'\b(?:skills|projects|leadership)\b', text):
                        strength = 3
                if strength:
                    self.roles[role][fid] = strength

    def plan(self, query, eligible, now=None):
        focused, roles = focus(query)
        if not re.search(r'\w', focused):
            return Plan(query, [], [])
        words = terms(focused)
        recent = []
        if isinstance(now, (int, float)) and math.isfinite(now):
            recent = sorted((fid for fid, ts in self.dates.items()
                             if fid in eligible and 0 <= now - ts <= 3600),
                            key=lambda fid: (-self.dates[fid], fid))[:4]
        # Generic intent (e.g. a résumé) can be stronger than a job description
        # which happens to repeat the wording in the email.
        explicit = []
        for role in sorted(roles):
            evidence = self.roles[role]
            options = [fid for fid in evidence if fid in eligible]
            # A role is already scored above. Do not count it again as a
            # distinguishing keyword when choosing between different versions.
            specifics = words - {'resume', 'transcript', 'offer', 'cover', 'letter', 'receipt', 'invoice'}
            def priority(fid):
                name = self.names[fid]
                # Favor portable originals over extracted text and numbered copies.
                return (-evidence[fid], fid not in self.portable, -len(specifics & terms(name)),
                        bool(re.search(r'\(\d+\)$', name)), len(name), fid)
            explicit.extend(sorted(options, key=priority)[:6])
        anchors = []
        if recent:
            fid = recent[0]
            if (not roles or any(fid in self.roles[r] for r in roles)) and words & self.evidence[fid]:
                anchors.append(fid)
        # Preserve a recently prepared candidate, and a canonical version.
        # Where several versions match, the model still chooses the remaining slots.
        if explicit and explicit[0] not in anchors:
            # If multiple formats share a stem, respect the model's choice
            # among them instead of promoting whichever file ID sorts first.
            same_stem = [fid for fid in explicit if self.names[fid] == self.names[explicit[0]]]
            if len(same_stem) == 1:
                anchors.append(explicit[0])
        return Plan(focused, list(dict.fromkeys(recent + explicit))[:10], anchors)
