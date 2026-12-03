# 오픈소스 선정과 재사용 계획

검증 기준일은 2026-12-03이다. 아래 라이선스는 해당 저장소의 표기 기준이다. 제품에 포함할 정확한 태그·SHA와 전이 의존성·NOTICE는 실제 번들 단계에서 재확인한다. 현재 앱은 mitmproxy 12.3.0을 공개 addon API로 연결하며 upstream 소스 코드를 복사·수정하지 않는다. 검증 환경의 45개 정확한 패키지 버전은 `reference/requirements-validation.lock`, 설치된 라이선스 파일 목록은 `docs/DEPENDENCIES.json`에 기록한다. 개발 venv에는 각 배포본의 원문 라이선스 metadata가 유지된다. 이 inventory는 출시용 SBOM·NOTICE의 완료를 의미하지 않는다.

## 채택과 참고의 구분

| 프로젝트 | 활용 방식 | 근거·이유 | 유지보수 경계 |
|---|---|---|---|
| [mitmproxy](https://github.com/mitmproxy/mitmproxy) | 프록시 엔진 채택, 참조 addon 제공 | MIT. HTTP·TLS 처리와 공개 addon API 재사용 | sidecar version 고정, private API·내부 test helper 금지 |
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) | PTY 터미널 채택 예정 | MIT. AppKit terminal rendering과 escape sequence 처리 | ProcessRunner와 분리. 앱 core가 SwiftTerm 타입을 참조하지 않음 |
| [GRDB](https://github.com/groue/GRDB.swift) | 제품 SQLite 계층 채택 예정 | MIT. migration·transaction·query 지원 | repository 밖에 Row·database 타입 노출 금지 |
| [Chrome DevTools MCP](https://github.com/ChromeDevTools/chrome-devtools-mcp) | 브라우저 연동 채택 예정 | Apache-2.0. 공식 브라우저 도구와 검사 기능 | BrowserDriver로 격리. 정확한 패키지 버전·Node runtime 고정 |
| [Pulse](https://github.com/kean/Pulse) | 네이티브 요청 상세·필터 UX 참고 | MIT. Apple 플랫폼 network logger | 앱에 주입하는 logger와 외부 MITM 프록시는 다른 제품 범위. Pulse UI 전체를 임베드하지 않음 |
| [ProxyPin](https://github.com/wanghongenpin/proxypin) | 규칙·트래픽 inspector UX 참고 | Apache-2.0. 캡처·변경 작업 흐름 | Flutter 스택 전체 도입은 하지 않음. 개별 코드 사용 시 출처·변경·NOTICE 기록 |
| [Gas Mask](https://github.com/2ndalpha/gasmask) | hosts 프로필 전환 UX 참고 | 로컬·remote·combined 프로필이라는 작업 모델 | 라이선스 텍스트를 이번 조사에서 확정하지 못해 소스·자산 재사용 대상에서는 제외 |
| [HTTP Toolkit](https://github.com/httptoolkit/httptoolkit) | 실행 대상 선택·검사 UX 참고 | 제품별 component는 AGPL, 공용 library는 별도 라이선스 | 제품 UI/server 코드는 복사하지 않음. permissive library는 개별 검토 |
| [Mockttp](https://github.com/httptoolkit/mockttp) | 엔진 대안 후보 | Apache-2.0. JS 통합·mock 중심 접근 | 초기에는 mitmproxy와 동시 도입하지 않음 |
| [Sparkle](https://github.com/sparkle-project/Sparkle) | 배포 단계 업데이트 후보 | MIT. macOS 업데이트 프레임워크 | 출시 시 서명·업데이트 검증과 추가 notices 확인 |

### 엔진 선택

mitmproxy를 선택한 이유는 트래픽 감시·TLS·규칙 hook을 재사용할 수 있고 custom native app과 addon 경계가 명확하기 때문이다. Mockttp는 TypeScript 테스트 도구 중심 제품이라면 좋은 대안이지만 두 엔진을 동시에 구현하면 TLS·규칙 의미·호환성 검증 비용이 배가된다. v1은 하나만 사용한다.

우선 공개 `request`, `response`, `error` hook과 문서화된 option을 사용한다. 엔진 CLI 옵션은 실행 시 `--options`와 호환성 테스트로 확인한다. 최신 stable 문서의 모든 기능이 번들 엔진에 존재한다고 가정하지 않는다. 업스트림 기본값에 의존하는 capture scope·connection strategy·confdir·listen host는 명시한다.

mitmproxy의 HTTP/3 지원이 앱 v1의 HTTP/3 지원을 의미하지 않는다. native CA key protection, body 저장, breakpoint semantics 등 앱 고유 보장은 별도로 구현·인수한다.

### 라이선스와 의존성 작업

각 실제 의존성에는 저장소 URL, 정확한 버전·SHA, 직접/전이 관계, SPDX 식별자, 원문 LICENSE·NOTICE 경로, 변경 사항, 연결 module, 업데이트 담당 역할을 기록한다. 배포물에는 원문 의무 고지를 포함한다. 이 선정 문서는 THIRD_PARTY_NOTICES를 대체하지 않는다.

참고만 한 제품과 실제 코드 의존성을 SBOM에서 섞지 않는다. permissive 여부만으로 보안·유지보수 품질을 판단하지 않고 업데이트 빈도, public API 안정성, 테스트, macOS 배포 적합성, 제거 비용을 함께 검토한다. 별도 프로세스로 실행한다는 사실만으로 라이선스 의무가 사라진다고 판단하지 않는다.

fork가 필요해지면 이유·base SHA·patch 목록·업스트림 PR·제거 조건을 ADR에 기록한다. v1은 upstream fork 없이 공개 확장점으로 구현하는 것을 기준으로 한다.

## 공식 확인 자료

- [mitmproxy LICENSE](https://github.com/mitmproxy/mitmproxy/blob/main/LICENSE)
- [mitmproxy addon API](https://docs.mitmproxy.org/stable/addons/overview/)
- [mitmproxy certificates](https://docs.mitmproxy.org/stable/concepts/certificates/)
- [ProxyPin LICENSE](https://github.com/wanghongenpin/proxypin/blob/main/LICENSE)
- [Pulse LICENSE](https://github.com/kean/Pulse/blob/main/LICENSE.md)
- [HTTP Toolkit component 안내](https://github.com/httptoolkit/httptoolkit#where-to-start)
