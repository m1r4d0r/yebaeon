// web-editor/pp6.js는 브라우저용 스크립트라 window.PP6에 자신을 건다. Worker에서 불러올 때 잠깐 빈 window를 둔다.
export const borrowed = !('window' in globalThis);
if (borrowed) globalThis.window = {};
