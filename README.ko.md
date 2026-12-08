# TrafficLab for macOS

[English](README.md) · [한국어](README.ko.md)

TrafficLab은 로컬 개발과 QA를 위한 macOS 트래픽 검사 앱입니다. HTTP·HTTPS 호출을 캡처하고, 전용 Chrome과 iOS 시뮬레이터에서 Hosts 프로필과 대체 응답을 테스트할 수 있습니다.

## macOS 설치

[최신 DMG 및 SHA-256](https://github.com/alzkdpf/TrafficLab/releases/latest)

Apple Silicon Mac용 빌드입니다. DMG를 열고 **TrafficLab.app**을 **Applications**로 드래그하세요. 캡처 엔진과 Python이 포함되어 있습니다. Chrome 연동에는 Google Chrome, Chrome DevTools MCP에는 Node.js와 npx가 필요합니다.

이 빌드는 ad-hoc 서명으로 배포됩니다. Apple 공증이 없어 첫 실행에서 macOS의 개발자 확인 안내가 표시될 수 있습니다. [Apple의 앱 열기 안내](https://support.apple.com/ko-kr/102445)

TrafficLab은 macOS 언어 설정에 맞춰 한국어 또는 영어를 표시합니다. 앱 언어를 따로 지정하려면 **시스템 설정 → 일반 → 언어 및 지역 → 응용 프로그램**에서 TrafficLab을 추가한 뒤 다시 여세요. GitHub에 공개된 버전과 소스의 기능 범위는 다를 수 있습니다.

## 데스크톱 앱 실행

**캡처 시작 → 캡처용 Chrome 열기** 순서로 실행하거나 테스트 클라이언트의 HTTP 프록시를 `127.0.0.1:8899`로 지정하세요. HTTPS 본문을 검사하려면 **검사 도메인**과 테스트 클라이언트의 캡처 CA 신뢰를 설정합니다.

호출 목록에서 도메인, 응답 본문, 메서드, 유형, 상태로 필터링할 수 있습니다. 상세 패널에서 헤더와 본문을 확인하고 **출력**에서 필터 결과를 JSON·HAR·CSV나 PDF로 저장합니다.

캡처한 개발 API 호출의 **행 우클릭 또는 작업 → 응답 변조 규칙 만들기**에서 정규식, HTTP 상태, 본문 유형과 내용을 지정하거나 로컬 UTF-8 파일을 불러올 수 있습니다. 규칙은 원래 URL의 프로토콜·호스트·포트를 사용합니다. HTTPS는 검사 도메인과 캡처 CA 신뢰가 필요합니다. 호출 목록 상단의 **응답 변조 규칙**에서 규칙을 관리하고 **변조된 호출만**을 켜서 적용 결과를 필터링합니다.

소스에서 앱을 빌드하려면 `bash scripts/build-app.sh`, 설치용 DMG를 만들려면 Apple Silicon Mac에서 `bash scripts/build-dmg.sh`를 실행하세요.

캡처한 헤더와 본문은 로컬 임시 데이터베이스에 저장합니다. 목록은 페이지당 최대 250건을 표시합니다. 한 세션에 최대 10만 건을 유지하며 데이터베이스 용량 한도에 도달하면 오래된 호출부터 더 일찍 제거합니다. **지우기**로 현재 이력을 삭제할 수 있습니다. 앱을 종료하면 세션 이력을 삭제하며 비정상 종료로 남은 이력은 다음 실행 시 정리합니다. 보관할 캡처는 출력 메뉴에서 내보낼 수 있습니다.

## Chrome·iOS Simulator에서 같은 테스트 도메인 열기

1. **Hosts 프로필**에 `127.0.0.1:3000 app.example.test`를 입력하고 **저장 및 적용**을 누릅니다. 여러 도메인을 등록하면 브라우저에서 열 도메인을 선택할 수 있습니다.
2. HTTP 프록시 모드에서 **캡처용 Chrome 열기** 또는 **iOS Simulator 열기**를 누릅니다. 두 버튼 모두 `https://app.example.test`를 열고, TrafficLab이 요청을 Mac의 HTTP 서버로 전달합니다.
3. HTTPS 검사를 위해 캡처용 Chrome과 테스트 대상 Simulator에서 TrafficLab의 **공개 CA**를 신뢰합니다. Simulator에는 Xcode와 iOS 런타임이 필요합니다. **시뮬레이터 프록시 켜기**는 활성 macOS 연결을 찾아 테스트 도메인에만 자동 프록시를 적용합니다. **끄기** 또는 캡처 중지 시 프록시를 비활성화하며, 이미 사용 중인 프록시 설정은 덮어쓰지 않습니다.

라우팅은 Mac의 루프백 주소(`127.0.0.1` 또는 `::1`)에 열린 HTTP 서버로 제한됩니다. 포트를 생략하면 80번을 사용합니다. 명시한 테스트 도메인은 활성 검사 범위에 추가되며, 목록에는 브라우저가 요청한 원래 URL이 표시됩니다. **저장 및 적용**은 관리자 인증을 거쳐 macOS의 `/etc/hosts`에 TrafficLab 전용 구역을 교체합니다. 기존 항목은 보존되며 **적용 해제**는 이 구역만 제거합니다. 시스템 hosts에는 주소와 이름만 기록하고 포트는 TrafficLab 프록시에서 사용합니다.

## 로컬 HTTPS 업스트림 CA

mkcert 등 사설 CA로 서명한 HTTPS 서버를 검사하려면 **엔진 설정 → 업스트림 TLS → PEM 파일 선택**에서 루트 CA의 공개 PEM 파일을 선택하고 캡처를 다시 시작하세요. 선택한 CA는 mitmproxy 기본 공개 CA에 추가됩니다. Chrome이 TrafficLab의 캡처 CA를 신뢰하는 단계는 별도입니다.

## 읽는 순서

1. [제품 및 기능 명세](docs/SPEC.md): 범위, 프로젝트 등록, 커스텀 명령, 인증서 보장, hosts, 규칙, 테스트, 인수 조건.
2. [구조와 설계 결정](docs/ARCHITECTURE.md): 모듈 책임, 프로세스 경계, 프로토콜, 저장·마이그레이션, ADR.
3. [화면과 사용자 흐름](docs/UX.md): 네이티브 화면, 상태, 오류·복구, 키보드 작업.
4. [오픈소스 선정](docs/OPEN_SOURCE.md): 실제 채택과 참고의 구분, 라이선스, 교체 비용.
5. [유지보수와 검증](docs/MAINTENANCE.md): 개발 시작, 문제별 진입점, 복구·업그레이드·인수 계획.
6. [구현 상태와 검증 기록](docs/IMPLEMENTATION_STATUS.md): 현재 기능, 33개 테스트와 실제 UI·MCP 검증.
7. [MCP 연결](docs/MCP.md): Claude·Codex Desktop 및 CLI 연결, Chrome DevTools와 도구 권한.

## 포함된 실행 자료

- `schemas/project.schema.json`: 프로젝트 및 커스텀 명령 설정의 JSON Schema.
- `examples/project.json`: 비밀정보가 없는 예시. 경로는 사용자 Mac에 맞게 변경해야 합니다.
- `reference/trafficlab`: 프로젝트 등록, 실행 계획, 런타임별 CA·프록시 주입, HTTPS 사전 검사, 커스텀 명령 실행 참조 코드.
- `reference/probe_addon.py`: 실제 mitmproxy에서 TLS 사전 검사 요청에 응답하는 addon.
- `reference/tests`: 설정·주입·실패 차단·실제 TLS를 검증하는 테스트.

```sh
cd reference
python3 -m unittest discover -s tests -v
python3 -m trafficlab validate ../examples/project.json
python3 -m trafficlab plan ../examples/project.json
```

`validate`는 설정 구조를 검사합니다. `plan`은 작업 폴더·실행 파일 존재 여부까지 확인하지만 명령이나 프록시를 실행하지 않습니다. 실제 `run`은 별도 mitmdump 및 CA를 준비한 뒤에만 가능합니다. 자세한 순서는 유지보수 문서를 따릅니다. 참조 코드는 Python 표준 라이브러리로 실행되며, 프록시 addon을 구동할 때만 mitmproxy가 필요합니다.
