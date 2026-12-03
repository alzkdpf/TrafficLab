# 구조와 설계 결정

## 책임과 의존 방향

앱은 SwiftUI·AppKit의 네이티브 클라이언트이며, 도메인 모델과 응용 서비스는 UI 프레임워크·특정 프록시 라이브러리에 의존하지 않는다. Python은 mitmproxy addon에만 사용하는 것이 최종 구조다. 참조 런처는 정책을 빠르게 검증하기 위한 Python 코드이며 제품의 Swift CommandService로 이식한다. 참조 런처를 별도의 영구 서버로 확장하지 않는다.

```text
App UI / CLI / App MCP
          │
          ▼
Application Services ──► Domain Models
          │                  ▲
          ▼                  │
Ports: ProxyEngine / ProcessRunner / HostStore / CertificateStore
       ProjectRepository / BrowserDriver / AgentProvider
          ▲
          │
Adapters: mitmdump / POSIX+SwiftTerm / XPC Helper / Security.framework
          GRDB / Chrome MCP+CDP / Claude SDK+Codex App Server
```

| 모듈 | 소유 책임 | 담당하지 않는 것 |
|---|---|---|
| Domain | 프로젝트·규칙·실행 모델, 불변식, 버전 타입 | 파일·UI·엔진 객체 |
| Application | 실행 준비, 상태 전이, 정책·범위 검증 | TLS 구현, 임의 shell parsing |
| ProjectStore | 프로젝트·명령·revision·secret 참조 | 원문 비밀정보 |
| ProcessRunner | env, cwd, argv, PTY, 프로세스 그룹, 종료 | 인증서 생성·hosts 쓰기 |
| ProxyAdapter | sidecar 수명주기, 기능 협상, addon 프로토콜 | 앱의 공개 데이터 스키마 결정 |
| HostService | 적용 계획, 전역 lease, 저널·병합 정책 | 관리자 권한 직접 보유 |
| PrivilegedHelper | 허용된 hosts·시스템 프록시 변경 | shell·AI·플러그인·임의 파일 쓰기 |
| CertificateService | CA ID·지문·유효기간·공개 bundle·rotation | 계정 OAuth 토큰 관리 |
| TrafficStore | message metadata·blob·검색·보존 | AI 지시 수행 |
| ScenarioRunner | 버전 고정, fixture, 반복, assertion, evidence | 자연어로 매번 성공 기준 재해석 |
| Integrations | 외부 SDK/MCP 버전 차이 흡수 | 별도 권한 우회 경로 |

## 프로세스와 통신

일반 UI·컨트롤러는 사용자 권한으로 실행한다. 실행별 mitmdump는 프로젝트 데이터와 프록시 포트를 분리한다. CA를 환경 단위로 재사용할 때도 실행별 규칙·상태는 분리하며 프로젝트 간 CA 재사용은 기본 금지한다. AI 프로세스는 CA 개인키와 Helper 접근 권한을 받지 않는다.

Swift와 addon은 사용자 전용 권한의 Unix domain socket을 사용한다. 제어 socket과 로그 stdout을 분리한다. 애플리케이션 메시지는 4바이트 big-endian length + UTF-8 JSON으로 frame하고 최대 1 MiB로 제한한다. body는 메시지에 넣지 않고 blob 참조로 전달한다. v1 단일 controller만 연결 가능하다.

```json
{
  "protocolVersion": 1,
  "type": "request",
  "id": "req-001",
  "runId": "run-001",
  "method": "rules.replace",
  "expectedRevision": 3,
  "payload": { "ruleSetRevision": 4, "rules": [] }
}
```

응답은 동일 id, result 또는 `{code, message, field, retryable}` 오류를 가진다. handshake에는 engineVersion, adapterVersion, protocolVersion, capability list, limits를 포함한다. `rules.replace`는 전체 검증 후 새 버전을 한 번에 교체한다. 진행 중 flow는 시작 시 잡은 버전을 유지한다. `set.enabled`와 개별 엔진 옵션으로 공개 API를 구성하지 않는다.

이벤트는 runId, eventId, seq, type, time, payload를 가진다. seq는 run 안에서 단조 증가한다. UI가 뒤처지면 요약 이벤트와 누락 범위를 알리고 저장소에서 재조회한다. 느린 UI 때문에 네트워크 처리를 무한 대기시키지 않는다. 초기 목표는 이벤트 큐 10,000건·flush 50ms이며 부하 테스트로 조정한다. 캡처 원본이 유실되면 해당 run은 incomplete로 기록한다.

XPC Helper는 audit token과 코드 서명·Team ID를 검사한다. 메시지는 구조화된 hosts 항목·기대 해시·transaction ID만 받는다. 임의 shell, 명령 문자열, 임의 파일 경로는 받지 않는다. CA 신뢰 등록은 프록시 환경 주입과 별도로 사용자 권한 절차를 거친다. entitlement·Helper 등록은 실제 서명한 앱으로 인수한다.

## 저장과 공유

Swift 앱은 GRDB/SQLite WAL로 메타데이터를 저장한다. body는 SHA-256 기반 blob 파일로 분리하고 본문은 기본 메타데이터 조회에 로딩하지 않는다. 파일 권한은 directory 0700·민감 파일 0600이다. 공개 CA도 자식 명령이 수정하지 않도록 실행 중 지문을 재검사한다. 같은 사용자 권한의 악성 프로세스로부터 격리되는 보안 경계는 아니다.

핵심 테이블은 projects, commands, environment_versions, rule_set_versions, scenario_versions, runs, flows, blobs, artifacts, transactions다. 소유 관계는 project ID·run ID 외래키로 명시한다. runtime 기록은 실행 파일 realpath·version·probe result를 포함한다. 재실행은 기존 기록을 변경하지 않고 새 run을 만든다.

프로젝트 공유 설정은 `project.schema.json`을 따른다. 비밀정보·CA 개인키·Mac 절대 경로·로그를 공유 파일에 포함하지 않는다. 기기별 실행 파일·폴더·secretRef는 local binding으로 분리하는 것이 출시 구조다. 제공된 예시의 절대 경로는 참조 런처용 로컬 설정이며 팀 공유용으로 그대로 배포하지 않는다.

JSON이 canonical 형식이고 YAML은 동일 스키마에 대한 후속 편집 포맷이다. unknown field와 지원하지 않는 major schemaVersion은 거부한다. enum은 임의 문자열을 받아 조용히 무시하지 않는다. DB migration은 forward-only·transaction·사전 백업을 사용한다. 다운그레이드는 구 DB 백업 복원이나 새 형식 export/import로 수행하며 새 DB를 구 앱으로 열지 않는다.

## 인증서와 sidecar의 현실적 경계

mitmproxy 기본 CA는 config directory의 PEM 개인키를 사용한다. 따라서 처음 제안한 “모든 CA 키는 Keychain 비추출 키”와 기본 sidecar를 그대로 결합할 수 없다. v1은 앱 전용 confdir 0700, CA 파일 0600, 개인키 export 금지, FileVault 환경·삭제 정책을 사용한다. Keychain에는 계정 비밀정보·암호화 보조키를 저장한다. 이는 Keychain 비추출 CA와 같은 보장이 아니다.

비추출 CA 키가 필수 요건이 되면 별도 signing service를 엔진에 연결할 수 있는지 기술 검증하고 ADR을 새로 작성한다. 내부 monkey patch로 임시 구현하지 않는다. CA rotation은 신규 실행을 새 CA로 전환하고 기존 실행 종료 후 구 CA 신뢰를 정리한다. 이전 인증서 지문·영향받는 프로젝트·rollback 조건을 표시한다.

## 설계 결정 기록

| ADR | 결정과 이유 | 비용·재검토 조건 |
|---|---|---|
| 001 | SwiftUI+AppKit 네이티브 앱. macOS 접근성·메뉴·대량 목록에 적합 | Swift·Python 유지 필요. Web UI 공유가 주력 되면 재검토 |
| 002 | 자체 TLS 엔진 대신 mitmproxy 공개 addon API | managed Python·번들 크기·서명 비용. private API가 필요해지면 기능 축소 또는 대체 검토 |
| 003 | 앱 도메인 스키마를 엔진 모델과 분리 | 변환 코드 필요. engine 업그레이드가 프로젝트 migration을 유발하면 경계 위반 |
| 004 | 초기 Swift+Python, AI용 TypeScript는 필요할 때 한정 도입 | 언어·런타임 수 증가를 제한. Claude SDK adapter가 실제 구현될 때 예외 문서화 |
| 005 | Strict는 사전 검사 기반 관리 실행 정책 | 우회 불가능한 OS 차단으로 홍보 금지. 네트워크 격리가 필요하면 NE 별도 설계 |
| 006 | hosts는 좁은 XPC Helper, 일반 실행은 사용자 권한 | Helper 서명·권한 인수 필요. shell 관리자 실행 기능을 Helper에 추가하지 않음 |
| 007 | 기존 오픈소스 앱 전체 fork 대신 기능별 의존·UX 참고 | 일부 UI를 새로 작성. 실제 재사용량이 크면 라이선스·업스트림 비용 비교 후 재검토 |
| 008 | 반복 테스트는 고정 DSL·assertion, AI는 작성·분석 | 탐색과 회귀 테스트의 UI 구분 필요 |
| 009 | 초기 한 run 직렬 테스트, 시스템 hosts 한 환경 lease | 처리량 제한. 격리된 fixture·브라우저·프록시가 준비되면 병렬 추가 |
| 010 | v1 파일 보호 CA, 비추출 Keychain CA는 후속 별도 결정 | 보호 수준을 UI·문서에 명시하고 개인키가 지원 번들에 들어가지 않도록 검증 |

## 구현 경로와 오류 코드

제품 소스는 `App/`, `Core/Domain/`, `Core/Application/`, `Adapters/`, `Helper/`, `Engine/`, `Tests/`, `docs/adr/`로 시작한다. 한 서비스가 프로젝트 저장·프로세스 실행·인증서 처리를 모두 담당하지 않는다. 단순 구조체까지 인터페이스를 만들지 않고 외부 IO 경계만 protocol로 추상화한다.

초기 공통 오류는 CONFIG_INVALID, SCHEMA_UNSUPPORTED, DIRECTORY_MISSING, EXECUTABLE_MISSING, ENV_RESERVED, CA_INVALID, CA_CHANGED, ENGINE_UNAVAILABLE, ENGINE_PROTOCOL_MISMATCH, PROBE_FAILED, RUNTIME_UNSUPPORTED, COMMAND_TIMEOUT, HOSTS_CONFLICT, REVISION_CONFLICT다. 메시지는 사용자 언어로 표시하되 코드와 진단 필드는 안정적으로 유지한다. 원문 stderr는 제한·마스킹한 별도 진단 필드로 처리한다.
