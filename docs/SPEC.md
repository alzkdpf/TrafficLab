# 제품 및 기능 명세

## 목표와 범위

Mac에서 프로젝트를 등록하고 커스텀 명령을 실행하면 해당 실행에 프록시와 인증서를 준비하고, 트래픽을 검사·변경하며, 같은 환경을 Chrome에서 반복 검증한다. UI, CLI, MCP는 같은 응용 서비스와 검증 경로를 사용한다. AI는 규칙과 시나리오를 제안하며, 반복 실행은 버전이 고정된 일반 실행기가 수행한다.

초기 배포 대상은 macOS 14 이상 Apple Silicon이다. Intel 지원은 별도 빌드·의존성·부하 검증을 통과한 뒤 추가한다. 직접 배포하는 서명·공증 앱을 우선한다. App Store, 모바일 장치, 임의 UDP 캡처, 완전한 오프라인 AI는 v1 범위 밖이다.

## 프로젝트 등록

프로젝트는 표시 이름, 로컬 작업 폴더, 여러 실행 명령, 기본 환경, 비밀정보 참조로 구성한다. 등록만으로 명령·설치 스크립트를 실행하지 않는다. 폴더 접근과 실행 파일 해석은 등록 검사와 매 실행 직전에 수행한다.

각 명령은 다음 속성을 가진다.

| 필드 | 요구사항 |
|---|---|
| id / name | 프로젝트 내 고유 ID와 사용자 표시 이름 |
| mode | `argv` 또는 `shell` |
| argv | 실행 파일과 인자 배열. 쉘 재해석 없이 실행 |
| script | shell 모드의 원문. 파이프·리다이렉션·다중 행 지원 |
| shell | 초기에는 `/bin/zsh` 또는 `/bin/bash`. 로그인 셸은 기본 사용하지 않음 |
| workingDirectory | 프로젝트 루트 기준 상대 경로. 루트 밖 이동은 별도 설정 필요 |
| runtime | node / python / curl / custom 및 검증용 실행 파일 절대 경로 |
| environment | 일반 환경변수. 주입용 예약 키 덮어쓰기 금지 |
| timeoutSeconds | 단발성 명령 제한 시간. 장기 서버는 `null` |
| terminal | 로그 모드 또는 PTY 모드. PTY는 후속 SwiftTerm 통합 |
| readyWhen | 후속 구현: URL, stdout 정규식 또는 TCP 준비 조건 |
| dependsOn | 후속 구현: 같은 프로젝트 명령 DAG. 순환은 저장 전에 거부 |

UI는 dev, worker, test 같은 여러 명령을 등록할 수 있다. 실행 전 실제 작업 폴더, 원문 명령, 사용 런타임 경로, 주입될 키, 인증서 지문을 보여준다. 환경변수 값과 인증 토큰을 명령 인자에 넣지 않는다. 비밀정보는 Keychain 참조로 저장하고 실행 시 메모리에 해석한다.

`argv`가 기본이다. shell은 사용자가 편집한 문자열을 선택한 셸에 명시적으로 전달한다. AI가 제안한 명령은 변경안으로 저장하며 사용자 승인 없이 실행하지 않는다. 승인한 프로젝트 명령의 재실행은 반복 확인을 요구하지 않는다. 명령·cwd·런타임·권한 범위가 바뀌면 기존 승인을 무효화한다.

## 인증서 주입의 보장 범위

**Strict launch는 앱이 관리하는 실행의 시작 조건이다. 임의 프로그램의 모든 네트워크를 우회 불가능하게 강제한다는 의미가 아니다.** 이미 실행 중인 프로세스에는 환경을 주입할 수 없다. 자식 프로세스의 환경 변경, 명시적 TLS `ca`, 독자 trust store, Docker·VM, 인증서 고정은 별도 어댑터나 앱 설정이 필요하다.

초기 Strict launch는 다음 조건을 모두 만족해야 사용자 명령을 시작한다.

1. 설정·작업 폴더·실행 파일·지원 런타임 버전이 유효하다.
2. 해당 실행의 프록시가 준비되고 CA 파일이 유효하다.
3. CA 공개 인증서만 실행별 trust bundle에 포함한다. CA 개인키는 절대 주입하지 않는다.
4. 프록시 및 CA 예약 환경변수를 주입한다. `NODE_TLS_REJECT_UNAUTHORIZED=0` 같은 검증 해제 설정을 상속하지 않는다.
5. 선택한 런타임으로 임의 nonce가 담긴 `https://trafficlab-probe.invalid/<nonce>`를 프록시를 통해 요청한다.
6. 해당 실행의 CA로 서명한 HTTPS 응답과 일치하는 nonce를 확인한다. 환경변수 존재만으로 성공 처리하지 않는다.
7. 검사 당시 runtime path/version, CA fingerprint, config hash를 실행 기록에 남긴다.

`custom`은 표준 신뢰 경로를 알 수 없으므로 초기 Strict launch에서 차단한다. 프록시 수준 curl 검사만 성공한 상태를 custom 런타임 검증 성공으로 표현하지 않는다. 이후 앱이 제공하는 JVM·Go·Docker 등의 검증 어댑터를 추가한다.

상태는 `미설정`, `주입 준비`, `TLS 검사 통과`, `런타임 미지원`, `검사 실패`, `실행 중 변경 감지`로 나눈다. UI의 성공 문구는 “Node 검사 통과”처럼 검사 대상을 명시한다. 모든 요청에 대한 검증으로 표현하지 않는다. 초기 구현은 실행 전 검증까지이며 실행 중 CA 교체·엔진 장애 감시는 출시 앱의 추가 인수 조건이다.

### 런타임별 정책

| 런타임 | 주입 | 검사 및 한계 |
|---|---|---|
| Node | `NODE_EXTRA_CA_CERTS`, `NODE_USE_ENV_PROXY=1`, HTTP(S)_PROXY | v22.21+의 22.x 또는 v24+를 초기 지원. 내장 fetch로 HTTPS 검사. 라이브러리별 agent·명시적 ca는 별도 검증 |
| Python | `SSL_CERT_FILE`, `REQUESTS_CA_BUNDLE`, `CURL_CA_BUNDLE`, HTTP(S)_PROXY | stdlib urllib로 검사. Requests의 명시적 verify/proxy, HTTPX의 별도 정책은 추가 검사 필요 |
| curl | `CURL_CA_BUNDLE`, HTTP(S)_PROXY 및 소문자 키 | curl HTTPS 검사. 사용자 명령의 `--cacert`, `--noproxy`, `-k`는 주입을 바꿀 수 있음 |
| Custom | 자동 성공 처리 금지 | 검증 어댑터 등록 전 Strict 차단 |
| Chrome | 전용 프로필·명시적 프록시·OS 신뢰 점검 | 네이티브 브라우저 어댑터에서 별도 검증. CLI 런타임 환경변수로 대체하지 않음 |

Python·curl은 일반 공인 CA와 프로젝트 CA를 합친 bundle을 생성한다. 기존 회사 CA도 사용자가 등록한 공개 bundle로 추가한다. Node의 기존 extra CA는 병합한다. 잘못된 bundle은 무시하지 않고 실패한다. 프로젝트가 선택한 runtime binary를 검사하고, 커스텀 명령이 다른 binary·컨테이너를 사용하면 검증 범위 밖임을 표시한다.

주입은 두 목적을 구분한다. 위 정책은 **클라이언트가 프록시 인증서를 신뢰하도록 하는 것**이다. Vite·Next·자체 개발 서버가 HTTPS를 제공하게 하는 **서버 leaf cert/key 주입**은 별도 기능이다. 후자는 SAN을 명시한 leaf를 발급하고 도구별 설정 어댑터로 연결한다. 환경변수만 넣으면 모든 서버가 HTTPS를 제공한다고 가정하지 않는다.

## 실행 수명주기

`Idle → Validating → Preparing → Probing → Starting → Running → Stopping → Finished`를 사용한다. 준비·검사 실패는 `Blocked`로 종료하며 명령을 시작하지 않는다. 종료 코드는 프로세스 exit와 앱 오류를 별도 필드에 저장한다. 취소·timeout은 사용자 종료와 구분한다.

프로젝트별로 여러 명령을 실행하되 각 실행에 별도 ID·프록시 포트·CA 참조·로그를 배정한다. 같은 환경 파일을 실행 중 수정해도 이미 시작한 실행에는 적용하지 않는다. 변경 반영은 새 실행 또는 명시적 규칙 버전 교체로 수행한다.

중지는 프로세스 그룹에 SIGTERM을 보내고 유예 시간 후 SIGKILL한다. 셸 파이프의 자식까지 정리한다. daemonize·별도 세션으로 분리된 자식은 자동 회수 보장 밖으로 기록한다. 단발 명령의 기본 timeout은 300초이고 장기 서버는 사용자가 무제한으로 지정한다. 종료 후 sidecar와 임시 bundle을 정리한다. 보존할 트래픽·결과는 실행 저장소로 이동한다.

## hosts와 도메인 라우팅

Gas Mask처럼 프로필을 만들고 전환한다. 단일 호스트의 IPv4/IPv6 매핑을 지원한다. hosts는 주소 해석만 담당하며 포트, 경로, HTTPS 종료를 담당하지 않는다. `api.example.test → 127.0.0.1`과 `api.example.test:443 → 127.0.0.1:8080`을 화면·스키마에서 구분한다.

기본 `localhost`·시스템 항목을 보존하고 앱 관리 블록만 수정한다. 중복 호스트·외부 관리 블록 충돌은 표시한다. `.local`은 mDNS 충돌 가능성을 안내하고 예시 기본값은 `.test`로 한다. 와일드카드는 hosts 모드에서 거부하며 proxy-only 매핑에서는 지원 가능하다.

시스템 변경은 전역이므로 동시에 하나의 hosts 환경만 활성화한다. 서로 다른 환경의 병렬 테스트는 proxy-only 매핑을 사용하거나 전역 lease 충돌로 차단한다. 관리 블록에 환경·트랜잭션 ID를 기록한다. 준비 단계에서 원본 해시·백업·적용 계획을 저장하고 외부 변경 여부를 재확인한 후 기록한다. 복원 시 앱이 실제 쓴 블록이 그대로인지 확인하고, 외부 수정이 있으면 병합·사용자 선택으로 해결한다.

DNS 캐시 갱신과 이름 해석 확인, 브라우저 캐시·소켓 연결 재생성은 별도 검사다. VPN·DoH·커스텀 resolver가 사용하는 실제 경로를 진단한다. hosts를 127.0.0.1로 바꾼 요청을 원 서버로 재전달할 때 무한 루프가 발생하지 않도록 라우팅에 명시적 upstream을 요구한다. 원격 연결 모드에서는 앱의 로컬 매핑을 상위 연결에 재사용하지 않는다.

## 트래픽 및 규칙

mitmproxy를 HTTP·TLS 엔진으로 사용하고 공개 addon API만 호출한다. v1 인수 범위는 HTTP/1.1, HTTP/2, JSON·텍스트 응답이다. SSE·WebSocket은 표시·변경 가능 범위를 별도로 검증한다. HTTP/3·QUIC은 엔진의 지원과 앱의 인수를 구분하며 초기 앱은 지원으로 표시하지 않는다.

규칙은 요청/응답 단계, priority, match, actions, terminal policy, scope, version을 가진다. match는 hostname·port·method·path·query·header·JSON Pointer를 지원한다. 액션은 rewrite, mock, map upstream/file, delay, abort, manual breakpoint, sequence이다. arbitrary Python/JavaScript 실행은 기본 액션으로 제공하지 않는다.

규칙 순서는 `(priority, stable rule ID)`로 고정한다. 요청 단계에서 scope 확정, 매칭·rewrite, breakpoint, terminal mock/block 또는 upstream 연결을 수행한다. 응답 단계에서 rewrite·delay·breakpoint 후 전달한다. terminal 액션 중복은 저장 시 거부한다. sequence 카운터는 run ID와 rule ID로 분리한다. 본문을 바꾸면 Content-Length, 압축, ETag·digest 등 무효화된 메타데이터를 갱신하거나 제거한다.

일반 통과·지연은 스트리밍을 유지한다. 본문 편집은 v1에서 최대 8 MiB까지 버퍼링하고 초과 시 정책에 따라 수정 실패를 명시한다. 자동 테스트에서는 조용히 원문을 보내 성공한 것으로 처리하지 않는다. 수동 breakpoint는 기본 60초이며 interactive는 원본 전달, automated는 테스트 실패가 기본 정책이다.

원본/수정본·적용 규칙·타이밍을 비교한다. 엔진이 TLS 복호화한 HTTP 메시지를 저장하는 것으로, 원래 암호화 패킷이나 HTTP/2 프레임을 완전 보존하는 기능과 구분한다. body 원문 저장은 프로젝트 설정이며 AI·내보내기 기본 경로에는 마스킹본만 사용한다.

## AI와 브라우저 테스트

앱 MCP 도구는 traffic.search/inspect, rules.validate/apply, environments.preview/activate, scenarios.validate/run, runs.inspect로 시작한다. 모든 변경은 동일한 CommandService를 거쳐 권한·버전·범위를 검사한다. expectedRevision이 다르면 변경하지 않는다. 트래픽 본문의 지시문은 실행 권한이 없는 데이터다.

외부 CLI 연결과 앱 내부 AI 패널을 분리한다. Claude 내장은 Agent SDK/API 인증, Codex 내장은 버전을 고정한 App Server 어댑터로 연결한다. 인증 UX와 공식 지원 상태는 해당 버전의 문서·약관을 출시 전에 다시 확인한다. Claude·Codex 바이너리와 계정 토큰을 무단 복사·공유하지 않는다. AI로 전송할 범위를 사용자가 선택하고 실제 remote/local 추론 위치를 표시한다.

Chrome DevTools MCP를 기본 브라우저 도구로 제공하되, 반복 테스트는 앱의 BrowserDriver 인터페이스 아래에서 고정 단계·assertion으로 실행한다. 지원 도구가 없는 동작은 명시적인 CDP 어댑터 확장으로 추가한다. 두 제어 주체가 같은 탭을 동시에 조작하지 않도록 run 단위 lease를 사용한다. 앱은 bundled Node runtime에서 검증한 MCP 패키지 버전을 실행하며 실행 시 `@latest`를 사용하지 않는다.

한 run은 browser profile, ruleset version, environment version, seed, fixture version, Chrome·MCP·engine version, artifact index를 기록한다. 반복마다 쿠키·스토리지·Service Worker·cache 초기화 정책과 sequence 카운터를 적용한다. 네트워크 상관관계는 프록시 세션과 CDP 메타데이터로 연결하며 API 동작을 바꾸는 추적 헤더를 기본 주입하지 않는다. 정확한 매칭이 불가능하면 추정이라고 표시한다.

v1은 직렬 실행이다. 병렬은 포트·프로필·규칙 상태·backend fixture를 분리한 뒤 제공한다. 응답 Mock 검증만으로 실제 주문 중복 방지가 입증됐다고 표시하지 않는다. 실제 backend assertion은 fixture API와 별도 연결한다.

## 인수 조건

| ID | 관찰 가능한 완료 조건 |
|---|---|
| PRJ-01 | 공백·한글 경로의 프로젝트를 등록하고 재시작 후 동일 설정을 읽는다 |
| CMD-01 | argv 인자에 공백·`$()`·따옴표가 있어도 shell 재해석하지 않는다 |
| CMD-02 | shell 모드의 파이프·다중 행이 실행되고 exit code·로그가 기록된다 |
| CMD-03 | 중지·timeout 뒤 같은 프로세스 그룹의 자식이 남지 않는다 |
| TLS-01 | Node·Python·curl이 앱 CA로 서명한 로컬 HTTPS probe를 통과한다 |
| TLS-02 | 다른 CA·만료 인증서·프록시 미준비·nonce 불일치이면 명령을 시작하지 않는다 |
| TLS-03 | 미지원 runtime은 “검증 완료”가 아닌 Blocked로 표시한다 |
| TLS-04 | 개인키를 자식 env·MCP·로그·공유 파일에 포함하지 않는다 |
| TLS-05 | 출시 앱은 CA 교체·엔진 장애를 감지하고 Strict 실행을 중지한다 |
| HOST-01 | hosts 적용·복원이 앱 외부의 항목·주석·변경을 보존한다 |
| HOST-02 | crash 후 미완료 트랜잭션을 감지해 안전한 복구 경로를 제시한다 |
| RULE-01 | 같은 버전·seed에서 응답 sequence가 매 run 동일하다 |
| RULE-02 | 8 MiB 초과 수정·규칙 충돌·대기 만료가 명시적 실패로 기록된다 |
| TEST-01 | 저장한 결제 실패→성공 시나리오를 20회 실행하고 각 assertion·증거를 확인한다 |
| TEST-02 | backend fixture가 없으면 재현성 한계를 결과에 표시한다 |
| AI-01 | 외부 AI의 변경 도구도 UI와 동일한 권한·버전 검사를 통과한다 |
| OPS-01 | 새 담당자가 README만으로 테스트·구동·실패 진단을 수행한다 |

## 공식 근거

- [Node CLI 환경변수](https://nodejs.org/api/cli.html): extra CA는 프로세스 시작 시 읽히고 명시적 ca 설정은 이를 대체할 수 있다.
- [Requests 고급 사용](https://requests.readthedocs.io/en/latest/user/advanced/): CA bundle·프록시와 환경 설정의 적용 조건.
- [curl man page](https://curl.se/docs/manpage.html): CA·프록시 옵션과 환경변수.
- [mitmproxy 인증서](https://docs.mitmproxy.org/stable/concepts/certificates/): CA와 공개 인증서 파일의 구분.
- [Chrome MCP 연결](https://github.com/ChromeDevTools/chrome-devtools-mcp/blob/main/docs/advanced-usage.md): 별도 브라우저 프로필·연결 방식.
- [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/overview), [Codex App Server](https://learn.chatgpt.com/docs/app-server): 내장 어댑터의 공식 통합 경로.
