# 구현 상태와 검증 기록

기준: 2026-12-03, Apple Silicon macOS 27.2.1, Swift 6.4.2, 빌드 SDK 26.5, mitmproxy 12.3.0, 검증 Python 3.14.10, Node 22.22.2.

## 자동 검증

| 영역 | 결과 | 포함 조건 |
|---|---|---|
| Python 설정·주입·실행·TLS·MCP | 28 tests 통과, skip 없음 | 실제 mitmdump, 실제 Node·Python·curl HTTPS handshake 포함 |
| Swift 화면 모델·출력 | 5 tests 통과 | URL·method·status 복합 필터, UTF-8 분할 수신, 중복 flow, JSON/HAR/CSV, engine ready 상태 |
| JSON Schema | 검증 통과 | Draft 2020-12 schema 자체·예시·잘못된 mode 조합 |
| macOS 앱 빌드 | 성공 | SwiftUI·AppKit executable 및 .app packaging |

CA가 없거나 다른 CA일 때 사용자 명령이 시작되지 않는지 검증했다. Shell 다중 행·파이프와 exit code 보존, timeout 후 자식 프로세스가 실행 상태로 남지 않는지도 검증했다. 시스템 hosts·프록시·인증서 신뢰를 변경하지 않았다.

## 네이티브 UI 관찰

앱의 실제 창에서 다음 흐름을 검증했다.

- 로컬 HTTP 서버에 GET 200, GET 503, POST 201 요청을 프록시로 전달하고 목록에 실제 3건 수집.
- MCP stdio initialize와 6개 도구 discovery 후 실제 앱에 8회 도구 호출. search·inspect·JSON/HAR/CSV 반환 확인.
- MCP에서 Errors 필터를 설정하자 데스크톱 목록도 1/3건으로 변경되는 것을 관찰.
- 503 호출의 요청·응답 헤더·본문을 inspector에서 확인.
- native Save dialog로 테스트용 캡처를 저장하고 정확히 503 한 건인지 파일 내용 검증.
- macOS 인쇄 대화상자에서 1페이지 preview와 PDF 출력을 확인한 뒤 취소. 물리 프린터로 전송하지 않음.
- 프로젝트 등록 화면에서 작업 폴더·다중 행 Shell 명령을 저장. 프로젝트별 CA 준비 뒤 TLS preflight 통과, MANAGED_COMMAND_OK 출력, HTTPS probe 성공, exit 0을 실행 로그에서 확인.
- MCP 설정 화면의 활성화 상태·Claude/Codex 명령 복사·JSON 복사 버튼 확인. 사용자의 외부 AI 설정 파일은 자동 수정하지 않음.

실제 캡처 및 호스트에서 생성된 테스트 결과물은 공개 소스에 포함하지 않는다. 자동 검증은 Python 28개와 Swift 5개로 총 33개다. 실제 Claude·Codex 클라이언트의 계정으로 대화하는 통합은 아직 수행하지 않았으며 stdio 프로토콜과 네이티브 앱의 왕복을 검증했다.

macOS 문서 폴더 권한은 사용자의 승인으로 처리했다. 시스템 hosts·프록시·CA 신뢰를 변경하지 않았으며 검증 후 프록시 엔진은 정상 종료했다. 앱과 MCP 소켓은 연결 가능한 상태로 유지한다.

## 현재 기능과 후속 작업

| 기능 | 현재 | 남은 작업 |
|---|---|---|
| 데스크톱 목록·검색·상세·출력 | native MVP | 큰 데이터 저장소, 고급 sorting·body 검색 |
| 프로젝트·명령 | 등록·편집, 프로젝트당 Shell 명령 1개 | 다중 명령·DAG·argv UI·PTY·Keychain secret |
| 인증서 주입 | Node·Python·curl launch preflight | 실행 중 rotation 감지, JVM·Docker·Go adapter |
| CA 생성 | mitmproxy의 프로젝트별 confdir | 신뢰 UX·rotation·수명주기 UI |
| hosts·로컬 라우팅 | 명세·인수 조건 | signed XPC Helper와 실제 변경·복원 |
| rewrite·mock·breakpoint | 명세·공개 addon 확장 경계 | DSL·편집기·flow diff·인수 테스트 |
| 외부 AI MCP | stdio·native bridge·6개 도구·연결 UI | 실제 Claude/Codex 클라이언트 등록·호환성 확대 |
| 앱 내부 AI·Chrome | 계약·권한·버전·재현성 명세 | Provider adapters·Chrome Driver·시나리오 runner |
| 배포 | 이 Mac용 ad-hoc 개발 앱 | standalone runtime, Developer ID, 공증, 깨끗한 Mac 설치 검증 |

인수 조건의 일부만 구현했으며 이 기록은 전체 제품이 완료됐다는 의미가 아니다. 후속 개발 시 SPEC의 ID를 PR·테스트 이름·릴리스 체크리스트에 연결한다.
