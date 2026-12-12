// 무대 화면 레이아웃 cue를 첫 장에 넣는 변환 모듈을 만든다.
// 작업 폴더의 변환.mjs에서 레이아웃을 정해 내보낸다.
//   import { stageCue } from '../../examples/무대-cue-넣기.mjs';
//   export default stageCue({ layoutName: '설교', layoutIndex: 1, layoutUUID: '…' });
// 판정 규칙:
// - 첫 장에 같은 레이아웃(layoutUUID) 무대 cue가 있으면 그대로.
// - 첫 장에 다른 레이아웃 무대 cue가 있으면 건너뜀.
// - 첫 장에는 없고 뒷장에만 무대 cue가 있으면 건너뜀.
// - 어느 장에도 무대 cue가 없으면 첫 장 cues 맨 앞에 하나 넣는다. 형식은 PP6가 저장한 무대 cue와 같다(enabled="false" 포함).
import { randomUUID } from 'node:crypto';

const attr = s => String(s).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;');
const read = (tag, name) => { const m = new RegExp(`\\s${name}="([^"]*)"`).exec(tag); return m ? m[1] : null; };

// 슬라이드 여는 태그 바로 다음부터 찾아 그 슬라이드의 cues 배열을 돌려준다. 다음 슬라이드에 닿으면 없음.
function cuesOf(xml, from, limit) {
  const open = /<array\b[^>]*rvXMLIvarName="cues"[^>]*?(\/?)>/g;
  open.lastIndex = from;
  const m = open.exec(xml);
  if (!m || m.index > limit) return null;
  if (m[1] === '/') return { open: m.index, openEnd: open.lastIndex, selfClosing: true, inner: '' };
  const tag = /<(\/?)array\b[^>]*?(\/?)>/g;
  tag.lastIndex = open.lastIndex;
  let depth = 1, t;
  while ((t = tag.exec(xml))) {
    if (t[2] === '/') continue;
    depth += t[1] ? -1 : 1;
    if (depth === 0) return { open: m.index, openEnd: open.lastIndex, selfClosing: false, inner: xml.slice(open.lastIndex, t.index) };
  }
  return null;
}

export function stageCue({ layoutName, layoutIndex, layoutUUID }) {
  if (!layoutUUID) throw new Error('layoutUUID가 필요합니다.');
  const cueXML = () => `<RVStageDisplayCue UUID="${randomUUID().toUpperCase()}" actionType="0" delayTime="0.000000" displayName="Stage Display" enabled="false" layoutIndex="${attr(layoutIndex)}" layoutName="${attr(layoutName)}" layoutUUID="${attr(layoutUUID)}" timeStamp="0.000000"></RVStageDisplayCue>`;
  return async function convert({ xml }) {
    const slide = /<RVDisplaySlide\b[^>]*?(\/?)>/g;
    const slides = [];
    let m;
    while ((m = slide.exec(xml))) slides.push({ at: m.index, end: slide.lastIndex, selfClosing: m[1] === '/' });
    if (!slides.length) return { 판정: '건너뜀', 까닭: '슬라이드를 찾지 못함' };
    const later = [];
    let first = null;
    slides.forEach((s, i) => {
      const limit = i + 1 < slides.length ? slides[i + 1].at : xml.length;
      const cues = s.selfClosing ? null : cuesOf(xml, s.end, limit);
      const stage = cues ? [...cues.inner.matchAll(/<RVStageDisplayCue\b[^>]*>/g)].map(c => ({ uuid: read(c[0], 'layoutUUID'), name: read(c[0], 'layoutName') })) : [];
      if (i === 0) first = { slide: s, cues, stage };
      else if (stage.length) later.push(i + 1);
    });
    if (first.stage.some(c => c.uuid === layoutUUID)) return { 판정: '그대로' };
    if (first.stage.length) {
      const names = [...new Set(first.stage.map(c => c.name || '이름 없음'))].join(', ');
      return { 판정: '건너뜀', 까닭: `1장에 다른 무대 레이아웃(${names})` };
    }
    if (later.length) return { 판정: '건너뜀', 까닭: `무대 cue가 뒷장에만 있음(${later.slice(0, 5).join('·')}${later.length > 5 ? '…' : ''}장)` };
    if (first.slide.selfClosing) return { 판정: '건너뜀', 까닭: '1장이 비어 있음' };
    const c = first.cues;
    let next;
    if (!c) next = xml.slice(0, first.slide.end) + `<array rvXMLIvarName="cues">${cueXML()}</array>` + xml.slice(first.slide.end);
    else if (c.selfClosing) next = xml.slice(0, c.open) + `<array rvXMLIvarName="cues">${cueXML()}</array>` + xml.slice(c.openEnd);
    else next = xml.slice(0, c.openEnd) + cueXML() + xml.slice(c.openEnd);
    return { 판정: '바꿈', xml: next };
  };
}
