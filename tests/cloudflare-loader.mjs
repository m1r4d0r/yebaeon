// Node에서 Worker 모듈을 바로 불러 시험할 때 Workers 런타임 전용 모듈(cloudflare:workers)을 빈 껍데기로 바꾼다.
export async function resolve(specifier, context, next) {
  if (specifier === 'cloudflare:workers') return { url: 'data:text/javascript,export class WorkerEntrypoint{}', shortCircuit: true };
  return next(specifier, context);
}
