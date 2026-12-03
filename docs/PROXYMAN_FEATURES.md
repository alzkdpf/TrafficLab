# Proxyman 기능 조사와 TrafficLab 명세

공식 문서의 macOS 대시보드와 Compose 화면을 기준으로 작업 흐름을 조사했다. 대시보드는 호출 탐색과 메시지 상세를 함께 보여준다. Compose는 전송 대상과 메서드를 먼저 지정하고 헤더·본문을 편집하는 별도 작업 화면을 둔다. TrafficLab은 기존 프로젝트 사이드바와 상세 패널을 유지하고 요청 편집을 네이티브 시트로 제공한다.

| 영역 | Proxyman | TrafficLab 구현 상태와 인수 기준 |
|---|---|---|
| 검사 | 호출 목록, 필터, 요청·응답 상세 | 기존 구현. 다중 메서드와 상태 필터를 조합하고 선택한 호출의 Raw·Pretty 본문 확인 |
| Repeat | 행 메뉴에서 캡처 요청 재전송 | 기존 구현. 활성 프록시를 통해 전송하고 목록에서 응답 확인 |
| Compose / Edit & Repeat | 새 요청, 기존 요청 편집, cURL 가져오기, 이력 | 이번 구현. 상단 **새 요청** 또는 행 메뉴 **편집 후 재전송**에서 메서드, URL, 헤더, 텍스트 본문 수정. 전송에는 프록시 준비가 필요하며 규격에 맞지 않는 입력은 차단. URL 쿼리는 URL 필드에서 편집 |
| Map Local / Remote | 조건에 맞는 호출에 로컬 응답 제공 또는 대상 변경 | 로컬 HTTP 모의 응답 구현. 정확한 URL과 메서드에 대해 지정한 상태·텍스트를 반환하고 응답 헤더에 적중을 표시. 64 KiB 이하 UTF-8 파일을 응답 본문으로 불러올 수 있다. 파일의 후속 수정은 다시 불러와야 한다. Map Remote는 로컬 HTTP 테스트 서버 사이의 URL 매핑을 지원한다 |
| Breakpoint | 요청·응답을 일시 정지하고 편집 | 로컬 HTTP 요청 또는 응답을 일시정지한다. 화면에서 계속·중단하거나 수집된 텍스트 본문을 64KiB까지 편집할 수 있다. 30초 뒤 504를 반환한다. 일시정지 중 URL·헤더·상태 코드 편집은 남아 있다. |
| Allow/Block, No Caching, Throttling | 범위 제어, 캐시 조정, 네트워크 조건 재현 | 로컬 HTTP 요청 지연과 조건부 요청 헤더를 제거하는 캐시 재검증을 지원한다. 전송 대역폭 제한은 남아 있다 |
| Diff, Protobuf, Scripting | 메시지 비교, 바이너리 검사, 규칙 확장 | 응답 비교 구현. 행 메뉴에서 기준을 지정한 뒤 다른 행에서 상태·헤더·본문을 나란히 확인. Protobuf·Scripting은 후속 |
| 기기 캡처·워크스페이스 | 여러 기기와 사용자 지정 도구 구성 | 후속. macOS 프로젝트 단위 실행을 먼저 안정화 |

Compose는 일반 HTTP(S)와 텍스트 본문을 지원한다. 인증 정보가 마스킹된 캡처는 해당 값을 가져오지 않는다. 잘렸거나 수집할 수 없는 본문의 편집 재전송은 차단한다. 응답은 기존 호출 목록에서 조회한다. cURL 가져오기, 멀티파트 편집기, 전송 이력은 후속 기능이다.

공식 참고 자료

- [macOS 대시보드와 기능 개요](https://proxyman.com/docs/)
- [Compose 화면과 기능](https://proxyman.com/docs/advanced-features/compose)
- [Repeat](https://proxyman.com/docs/advanced-features/repeat)
- [Map Local](https://proxyman.com/docs/advanced-features/map-local)
- [Breakpoint](https://proxyman.com/docs/advanced-features/breakpoint)
- [도구 모음](https://proxyman.com/docs/basic-features/customize-toolbar)

## HTTPS 검증

공개 NAVER 페이지에 로컬 프록시를 통해 GET 요청을 보냈다. 임시 CA를 curl 실행에만 전달하면 HTTP 200이 수집됐다. 기본 인증서 설정으로는 curl 60 오류가 발생했고, 앱이 읽는 캡처 스트림에 TLS 실패 항목이 기록됐다. 해당 항목의 Raw와 Pretty는 TLS 진단 JSON을 보여준다. 암호문 덤프와 복호화된 HTTP 메시지는 제공되지 않는다.

## 로컬 규칙 검증

로컬 서버와 실제 프록시를 연결해 매핑된 경로 도착, 일시정지 후 계속, 캐시 조건 제거 및 no-cache 전달, 설정한 지연 적용을 확인했다. 현재 캡처당 단일 규칙을 사용한다.

로컬 응답 일시정지 검증에서 200 응답을 보류한 뒤 본문을 다른 길이의 문자열로 바꾸었다. 클라이언트가 수정된 전체 문자열을 수신했다.

## 일반 캡처의 도메인 범위

사이드바의 일반 캡처를 선택하고 상단에 호스트 이름을 쉼표로 구분해 입력한다. 예를 들어 `www.naver.com`은 그 호스트만 포함한다. 빈 목록은 기존 전체 캡처 동작을 유지한다. 이 설정은 다음 캡처 시작 시 적용된다. macOS 또는 클라이언트의 HTTP/HTTPS 프록시를 앱에 표시된 루프백 주소로 지정한다. HTTPS 검사가 필요한 클라이언트에는 일반 캡처의 공개 CA를 신뢰하도록 설정한다.

선택한 호스트는 HTTPS 검사 허용 목록에 추가된다. 애드온은 별도로 각 HTTP 요청 호스트를 확인해 범위 밖 호출을 목록과 규칙 적용에서 제외한다. 로컬 테스트 규칙은 지정된 캡처 범위에 속하는 로컬 HTTP 요청에 적용된다. 앱을 종료하면 캡처가 끝난다. macOS 네트워크 설정과 CA 신뢰는 앱이 자동으로 변경하지 않는다.

### Mac 앱 직접 캡처

일반 캡처에서 **Mac 앱 직접 캡처**를 선택하면 엔진의 macOS Local Capture 모드가 실행된다. 시스템 HTTP 프록시 설정과 별개로 지원되는 발신 연결을 수집한다. 쉼표로 구분한 프로세스 이름 또는 PID를 지정할 수 있다. 첫 실행에서 macOS가 엔진의 네트워크 확장 승인을 요청할 수 있다. 프로젝트 실행과 앱의 명시적 프록시를 사용하는 재전송은 HTTP 프록시 모드에서 사용한다.

도메인 제한에는 기존 정확한 호스트 목록을 사용한다. macOS Local Capture와 도메인 제한은 엔진 지원 범위에 의존하며, 복호화되지 않은 연결 전체를 목록에 기록하는 기능은 별도 작업이다.

[mitmproxy Local Capture 문서](https://docs.mitmproxy.org/stable/concepts/modes/#local-capture)
