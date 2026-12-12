// 살피기용 변환 모듈: 문서를 바꾸지 않고, 슬라이드에 걸린 cue를 찾아 건너뜀.tsv의 까닭 칸에 적는다.
// cue가 하나도 없는 문서는 '그대로'로 센다. 확인 명령에만 쓰고 올리기에는 쓰지 않는다.
// 까닭 칸 형식: "장 번호: cue 종류(이름) · …", 장 번호는 문서 안 슬라이드 순서(1부터).

function block(xml, from) {
  const open = /<array\b[^>]*rvXMLIvarName="cues"[^>]*?(\/?)>/g;
  open.lastIndex = from;
  const m = open.exec(xml);
  if (!m) return null;
  if (m[1] === '/') return { start: m.index, end: open.lastIndex, inner: '' };
  const tag = /<(\/?)array\b[^>]*?(\/?)>/g;
  tag.lastIndex = open.lastIndex;
  let depth = 1, t;
  while ((t = tag.exec(xml))) {
    if (t[2] === '/') continue;
    depth += t[1] ? -1 : 1;
    if (depth === 0) return { start: m.index, end: tag.lastIndex, inner: xml.slice(open.lastIndex, t.index) };
  }
  return null;
}

function describe(inner) {
  const out = [];
  const tag = /<(\/?)([\w:]+)\b([^>]*?)(\/?)>/g;
  let depth = 0, m;
  while ((m = tag.exec(inner))) {
    if (m[1]) { depth -= 1; continue; }
    if (depth === 0) {
      const named = /\s\w*[Nn]ame\w*="([^"]+)"/.exec(m[3]);
      out.push(named ? `${m[2]}(${named[1]})` : m[2]);
    }
    if (!m[4]) depth += 1;
  }
  return out;
}

export default async function convert({ xml }) {
  const slide = /<RVDisplaySlide\b[^>]*>/g;
  const found = [];
  let m, n = 0;
  while ((m = slide.exec(xml))) {
    n += 1;
    const b = block(xml, slide.lastIndex);
    if (!b) continue;
    const next = xml.indexOf('<RVDisplaySlide', slide.lastIndex);
    if (next !== -1 && b.start > next) continue;
    const cues = describe(b.inner);
    if (cues.length) found.push(`${n}: ${cues.join(', ')}`);
  }
  if (!n) return { 판정: '건너뜀', 까닭: '슬라이드를 찾지 못함' };
  if (!found.length) return { 판정: '그대로' };
  return { 판정: '건너뜀', 까닭: `cue 있음 · ${found.join(' · ')}`.slice(0, 500) };
}
