import test from 'node:test';
import assert from 'node:assert/strict';
import { stageCue } from '../tools/bulk/examples/무대-cue-넣기.mjs';
// 일괄 도구의 무대 cue 변환 모듈: 판정 규칙과 넣는 자리.
const SERMON = 'AAAAAAAA-0000-0000-0000-000000000001', PRAISE = 'BBBBBBBB-0000-0000-0000-000000000002';
const cue = (uuid, name, closed = false) => `<RVStageDisplayCue UUID="X" actionType="0" delayTime="0.000000" displayName="Stage Display" enabled="false" layoutIndex="0" layoutName="${name}" layoutUUID="${uuid}" timeStamp="0.000000"${closed ? '/>' : '></RVStageDisplayCue>'}`;
const slide = (cues = '', bg = '') => `<RVDisplaySlide UUID="S" label=""><array rvXMLIvarName="cues">${cues}</array>${bg}<array rvXMLIvarName="displayElements"><RVTextElement><array rvXMLIvarName="x"></array></RVTextElement></array></RVDisplaySlide>`;
const doc = (...slides) => `<RVPresentationDocument><array rvXMLIvarName="groups"><RVSlideGrouping><array rvXMLIvarName="slides">${slides.join('')}</array></RVSlideGrouping></array></RVPresentationDocument>`;
const praise = stageCue({ layoutName: '찬양', layoutIndex: 0, layoutUUID: PRAISE });

test('stage cue: no cue anywhere → one cue at the front of slide 1 only', async () => {
  const before = doc(slide('<RVAudioCue displayName="a"/>'), slide());
  const out = await praise({ xml: before });
  assert.equal(out.판정, '바꿈');
  const cues = [...out.xml.matchAll(/<RVStageDisplayCue\b[^>]*>/g)];
  assert.equal(cues.length, 1);
  assert.match(cues[0][0], /layoutName="찬양"/);
  assert.match(cues[0][0], new RegExp(`layoutUUID="${PRAISE}"`));
  assert.match(cues[0][0], /enabled="false"/);
  assert.match(cues[0][0], /UUID="[0-9A-F-]{36}"/);
  assert.ok(out.xml.indexOf('<RVStageDisplayCue') < out.xml.indexOf('<RVAudioCue'));
  assert.ok(out.xml.indexOf('<RVStageDisplayCue') < out.xml.indexOf('<RVDisplaySlide', 10 + out.xml.indexOf('<RVDisplaySlide')));
  assert.equal(out.xml.replace(/<RVStageDisplayCue\b[^>]*><\/RVStageDisplayCue>/, ''), before);
});

test('stage cue: empty or self-closing cues array is filled', async () => {
  const selfClosed = doc(`<RVDisplaySlide UUID="S"><array rvXMLIvarName="cues"/><array rvXMLIvarName="displayElements"></array></RVDisplaySlide>`);
  const out = await praise({ xml: selfClosed });
  assert.equal(out.판정, '바꿈');
  assert.match(out.xml, /<array rvXMLIvarName="cues"><RVStageDisplayCue [^>]*><\/RVStageDisplayCue><\/array><array rvXMLIvarName="displayElements">/);
  const none = doc(`<RVDisplaySlide UUID="S"><array rvXMLIvarName="displayElements"></array></RVDisplaySlide>`);
  assert.match((await praise({ xml: none })).xml, /<RVDisplaySlide UUID="S"><array rvXMLIvarName="cues"><RVStageDisplayCue /);
});

test('stage cue: same layout on slide 1 → 그대로, even with cues on later slides', async () => {
  assert.deepEqual(await praise({ xml: doc(slide(cue(PRAISE, '찬양', true)), slide(cue(PRAISE, '찬양'))) }), { 판정: '그대로' });
  assert.deepEqual(await praise({ xml: doc(slide(cue(PRAISE, ''))) }), { 판정: '그대로' });
});

test('stage cue: other layout on slide 1 or stage cue only on later slides → 건너뜀', async () => {
  const other = await praise({ xml: doc(slide(cue(SERMON, '설교')), slide()) });
  assert.equal(other.판정, '건너뜀');
  assert.match(other.까닭, /1장에 다른 무대 레이아웃\(설교\)/);
  const later = await praise({ xml: doc(slide(), slide(), slide(cue(PRAISE, '찬양')), slide(cue(PRAISE, '찬양'))) });
  assert.equal(later.판정, '건너뜀');
  assert.match(later.까닭, /뒷장에만.*3·4장/);
  assert.equal((await praise({ xml: '<RVPresentationDocument/>' })).판정, '건너뜀');
});

test('stage cue: a clear cue on a later slide does not stop insertion', async () => {
  const out = await praise({ xml: doc(slide(), slide('<RVClearCue displayName="모두 제거"/>')) });
  assert.equal(out.판정, '바꿈');
});
