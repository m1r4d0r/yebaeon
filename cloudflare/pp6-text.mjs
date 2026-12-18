import { borrowed } from './pp6-global.mjs';
import '../web-editor/pp6.js';
// 문서 XML에서 글상자 글만 읽고 고친다. RTF 서식은 Studio와 같은 PP6.setText 규칙(바뀐 부분만 앞 글자 서식을 이어받음)으로 다시 쓴다.
// DOM 없이 문자열에서 RTFData 자리만 찾아 바꾸므로 나머지 XML은 한 글자도 바뀌지 않는다.
const PP6 = globalThis.window.PP6;
if (borrowed) delete globalThis.window;
const BOX = /<NSString\b((?:[^>"']|"[^"]*"|'[^']*')*)>([\s\S]*?)<\/NSString\s*>/g;
const ATTR = (tag, name) => new RegExp(`\\b${name}\\s*=\\s*("([^"]*)"|'([^']*)')`).exec(tag)?.slice(2).find(v => v !== undefined) ?? '';
const unescape = value => value.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, '&');

// 글상자 목록: 번호, 몇째 장, 장 이름, 그룹 이름, 글.
export function textBoxes(xml) {
  const marks = [...xml.matchAll(/<(RVDisplaySlide|RVSlideGrouping)\b((?:[^>"']|"[^"]*"|'[^']*')*)>/g)].map(m => ({ at: m.index, kind: m[1], tag: m[2] }));
  const boxes = []; let slide = 0, group = '', label = '', mark = 0;
  for (const m of xml.matchAll(BOX)) {
    if (!/\brvXMLIvarName\s*=\s*(["'])RTFData\1/.test(m[1])) continue;
    for (; mark < marks.length && marks[mark].at < m.index; mark++) {
      if (marks[mark].kind === 'RVSlideGrouping') group = unescape(ATTR(marks[mark].tag, 'name'));
      else { slide++; label = unescape(ATTR(marks[mark].tag, 'label')); }
    }
    const start = m.index + m[0].indexOf('>') + 1;
    boxes.push({ index: boxes.length, slide, label, group, text: PP6.parseRTF(m[2]).text, start, end: start + m[2].length, rtf: m[2] });
  }
  return boxes;
}
// 사람과 Claude가 읽는 목록. 장이 바뀌면 머리줄을 다시 쓴다.
export function textOutline(boxes) {
  const lines = []; let last = null;
  for (const b of boxes) {
    if (b.slide !== last) { lines.push(`${b.slide}장${b.group ? ' · ' + b.group : ''}${b.label ? ' · ' + b.label : ''}`); last = b.slide; }
    lines.push(`  [${b.index}] ${b.text.replace(/\n/g, '\n      ')}`);
  }
  return lines.join('\n');
}
// boxes: [{index,text}] 글상자 통째로 바꾸기. replace: [{find,replace}] 모든 글상자에서 찾아 바꾸기(없으면 오류).
export function editText(xml, { boxes = [], replace = [] }) {
  const list = textBoxes(xml), next = new Map();
  for (const edit of boxes) {
    const box = list[edit.index];
    if (!box) throw new Error(`[${edit.index}]번 글상자가 없습니다.`);
    next.set(box.index, edit.text);
  }
  const counts = [];
  for (const rule of replace) {
    let found = 0;
    for (const box of list) {
      const before = next.has(box.index) ? next.get(box.index) : box.text;
      const parts = before.split(rule.find);
      if (parts.length > 1) { found += parts.length - 1; next.set(box.index, parts.join(rule.replace)); }
    }
    if (!found) throw new Error(`"${rule.find}"를 찾지 못했습니다.`);
    counts.push({ find: rule.find, count: found });
  }
  let out = '', at = 0; const changed = [];
  for (const box of list) {
    if (!next.has(box.index) || next.get(box.index) === box.text) continue;
    const parsed = PP6.parseRTF(box.rtf), text = next.get(box.index);
    out += xml.slice(at, box.start) + PP6.runsRTF(PP6.replaceRuns(parsed.runs, parsed.text, text, parsed.emptyStyle), parsed.emptyStyle);
    at = box.end; changed.push({ index: box.index, slide: box.slide, before: box.text, after: text });
  }
  return { xml: out + xml.slice(at), changed, counts };
}
