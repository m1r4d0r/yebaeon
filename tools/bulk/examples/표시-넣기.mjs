// 시험용 변환 모듈: 문서 notes 끝에 표시 한 글자(✓)를 넣는다. 틀 검사용이며 운영에는 쓰지 않는다.
// 변환 모듈은 함수 하나를 기본으로 내보낸다. 받는 것: { xml(서버 최신본 문자열), doc: { id, path, version, sha256 } }
// 돌려주는 것: { 판정: '바꿈', xml, 그림?: [{ 경로, 바이트 | 파일 }] } · { 판정: '그대로' } · { 판정: '건너뜀', 까닭 }
const MARK = '✓';
const escape = s => s.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;');
export default async function convert({ xml }) {
  const open = /<RVPresentationDocument\b[^>]*>/.exec(xml);
  if (!open) return { 판정: '건너뜀', 까닭: 'PP6 문서 머리를 찾지 못함' };
  const tag = open[0], notes = /\snotes="([^"]*)"/.exec(tag);
  if (notes && notes[1].endsWith(MARK)) return { 판정: '그대로' };
  const next = notes ? tag.replace(notes[0], ` notes="${notes[1]}${escape(MARK)}"`) : tag.replace(/^<RVPresentationDocument\b/, `<RVPresentationDocument notes="${escape(MARK)}"`);
  return { 판정: '바꿈', xml: xml.slice(0, open.index) + next + xml.slice(open.index + tag.length) };
}
