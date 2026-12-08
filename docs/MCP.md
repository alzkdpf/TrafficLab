# Claude와 Codex 연결

TrafficLab은 로컬 MCP stdio 서버를 제공합니다. AI 클라이언트가 Python adapter를 실행하고 adapter가 실행 중인 데스크톱 앱의 사용자 전용 Unix socket에 연결합니다. 네트워크 포트를 공개하지 않으며 HTTP/SSE remote server가 아닙니다. 앱을 종료하거나 MCP 연결을 끄면 도구는 연결 불가 오류를 반환합니다.

## 앱에서 연결

1. **엔진 설정 → MCP 연결**에서 연결 프롬프트를 확인하고 **Claude** 또는 **Codex**와 실행 환경을 선택합니다.
2. 캡처용 Chrome이 준비돼 있지 않으면 TrafficLab이 전용 Chrome을 엽니다. 앱은 TrafficLab의 `app_status`와 Chrome DevTools의 `list_pages` 응답을 확인합니다.
3. Desktop 연결은 앱의 새 채팅에 프롬프트 초안을 엽니다. 이미 실행 중인 Desktop에서 새 MCP 도구가 안 보이면 앱을 완전히 종료하고 연결 메뉴를 다시 실행합니다.
4. CLI 연결은 Terminal 세션에 시작 프롬프트를 전달합니다.

| 클라이언트 | 등록 방식 |
|---|---|
| Claude Desktop | 기존 `claude_desktop_config.json`에 TrafficLab 항목 두 개를 병합 |
| Claude Code | 해당 터미널 세션에서 `--mcp-config`로 불러오기 |
| Codex Desktop 및 CLI | Codex CLI의 `mcp add`로 사용자 설정에 등록 |

`trafficlab`은 앱의 로컬 소켓을 사용합니다. `trafficlab-chrome`은 전용 Chrome 프로필의 `DevToolsActivePort`를 읽어 루프백 WebSocket에 연결합니다. 이 포트는 창을 실행할 때 할당됩니다. 캡처용 Chrome을 다시 열어 포트가 바뀌면 AI 클라이언트의 MCP 세션도 다시 시작합니다.

Chrome 도구에는 Node.js 및 npx가 필요합니다. 최초 실행에서 npx가 고정 버전의 `chrome-devtools-mcp`를 내려받습니다. 앱을 옮기거나 Python 경로를 변경한 경우 연결 메뉴를 다시 실행합니다.

## 제공 도구

| 도구 | 입력과 결과 |
|---|---|
| `app_status` | 캡처·엔진 준비 상태, 전체·화면 호출 수, MCP 상태 |
| `projects_list` | 프로젝트 ID·이름. 실행 스크립트·secret은 반환하지 않음 |
| `traffic_search` | query, method, status, limit(1–200), offset으로 메타데이터 검색 |
| `traffic_inspect` | id로 요청·응답 헤더·64 KiB 제한 본문 조회 |
| `traffic_export` | query, method, status, format(json/har/csv), limit으로 텍스트 반환. 파일 쓰기 없음 |
| `response_overrides_list` | 로컬 응답 변조 규칙의 ID·대상·정규식·상태·활성 여부 조회 |
| `response_override_create` | 캡처한 flow_id를 기준으로 로컬 개발용 대체 응답 등록. 상태·본문·Content-Type 및 선택 정규식 지원 |
| `response_override_set_enabled` | rule_id와 enabled로 기존 규칙 켜기·끄기 |
| `traffic_set_filter` | query, method, status를 앱 화면에 반영. 트래픽 자체를 변경하지 않음 |

method는 All/GET/POST/PUT/PATCH/DELETE/OPTIONS/HEAD, status는 All, Errors, 1xx–5xx, 개별 상태 코드 및 연결 실패(0)를 지원합니다. export는 최대 200건·응답 크기 제한을 적용합니다. 전체 메모리 호출 중 검색 조건을 적용하며 현재 UI 선택과 독립적입니다. 화면을 변경하려면 `traffic_set_filter`를 명시적으로 사용합니다.

사용 예:

> TrafficLab에서 실패한 결제 요청을 검색하고 요청·응답을 비교해줘. 화면에도 실패 요청만 보여줘.

예상 도구 흐름은 `app_status → traffic_search(query="payment", status="Errors") → traffic_inspect(id=...) → traffic_set_filter(status="Errors")`입니다. 현재 buffer에서 지워진 ID는 FLOW_NOT_FOUND로 반환합니다.

## 권한과 호환성

socket은 앱 전용 0700 디렉터리에 0600으로 생성합니다. 같은 macOS 사용자로 실행한 로컬 MCP 클라이언트만 OS 파일 권한 범위에서 연결할 수 있습니다. 이는 동일 사용자 악성 프로세스까지 격리하는 보안 경계가 아닙니다. 앱 설정에서 MCP 연결을 끌 수 있습니다.

민감 헤더는 수집 단계에서 마스킹하지만 URL·본문에는 비밀정보가 있을 수 있습니다. 외부 AI 클라이언트가 조회한 데이터는 그 클라이언트의 모델 제공자에게 전송될 수 있습니다. 연결 자체가 오프라인 추론을 의미하지 않습니다. Shell·프로젝트 명령 실행, hosts·CA 신뢰 변경, 개인키 조회는 현재 MCP 도구로 제공하지 않습니다.

지원 protocol version은 2025-06-18입니다. initialize에서 이 버전을 협상하고 notifications/initialized 후 도구를 제공합니다. stdio는 JSON-RPC 한 줄당 한 메시지이며 stdout에 로그를 쓰지 않습니다. private native bridge는 MCP가 아닌 version 1 내부 프로토콜입니다. 두 프로토콜의 변경은 별도 버전으로 관리합니다.

## 검증과 문제 해결

- `app_status`가 실패하면 앱 실행 여부·설정의 MCP 활성화·socket 위치를 확인합니다.
- 앱은 열려 있으나 호출이 없으면 engineReady와 실제 앱의 프록시 설정을 확인합니다. MCP 연결 성공과 캡처 성공은 별개입니다.
- 별도 사용자·SSH 계정·컨테이너에서는 socket 권한을 넓히지 말고 동일 사용자 로컬 클라이언트로 실행합니다.
- 앱 두 개를 동시에 열면 기존 active socket을 뺏지 않고 오류를 표시합니다. 사용할 앱 하나만 유지합니다.
- `reference/tests/test_mcp.py`는 lifecycle, tool discovery, argument validation, 실패 응답, socket roundtrip, stdout 규약을 검증합니다.

공식 연결·규약: [MCP stdio](https://modelcontextprotocol.io/specification/2025-06-18/basic/transports), [MCP lifecycle](https://modelcontextprotocol.io/specification/2025-06-18/basic/lifecycle), [Claude MCP](https://code.claude.com/docs/en/mcp), [Codex MCP](https://learn.chatgpt.com/docs/extend/mcp).
