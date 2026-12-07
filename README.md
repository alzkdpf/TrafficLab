# TrafficLab macOS 개발 명세

TrafficLab은 프로젝트 실행, HTTPS 트래픽 검사·변경, hosts 환경 전환, Claude·Codex 및 Chrome 테스트를 통합하는 macOS 개발 도구의 가칭입니다. 이 폴더에는 네이티브 데스크톱 MVP와 구현자가 인계받을 수 있는 명세가 있습니다. 현재 앱은 실제 호출 목록·검색·필터·상세·출력과 프로젝트 커스텀 명령 실행을 제공합니다. hosts·규칙 편집·AI·Chrome 자동화는 후속 단계입니다.

## macOS 설치

[TrafficLab DMG 다운로드](https://github.com/alzkdpf/TrafficLab/releases/latest/download/TrafficLab-0.1.3-macOS-arm64.dmg) · [릴리스 및 SHA-256](https://github.com/alzkdpf/TrafficLab/releases/latest)

Apple Silicon Mac용 빌드입니다. DMG를 열고 **TrafficLab.app**을 **Applications**로 드래그하세요. 캡처 엔진과 Python이 포함되어 있습니다. Chrome 연동에는 Google Chrome, Chrome DevTools MCP에는 Node.js와 npx가 필요합니다.

이 빌드는 ad-hoc 서명으로 배포됩니다. Apple 공증이 없어 첫 실행에서 macOS의 개발자 확인 안내가 표시될 수 있습니다. [Apple의 앱 열기 안내](https://support.apple.com/ko-kr/102445)

## 데스크톱 앱 실행

일반 캡처는 **캡처 시작 → 캡처용 Chrome 열기** 순서로 사용합니다. 등록한 프로젝트에서 명령을 실행하려면 아래 순서를 따릅니다.

1. `프로젝트 등록`에서 폴더·Shell 명령·검증 런타임을 저장합니다.
2. `캡처 시작` 후 `프로젝트 실행`을 누릅니다. TLS 사전 검사 후 명령을 실행합니다.
3. 호출 목록에서 URL 검색·메서드·상태 필터를 조합합니다.
4. 호출을 선택해 요청·응답 헤더와 본문을 확인합니다.
5. `출력`에서 현재 필터 목록을 JSON·HAR·CSV로 내보내거나 인쇄·PDF 저장합니다.

프로젝트 외부의 앱·브라우저는 프록시를 127.0.0.1:8899로 지정하고 필요 시 앱 CA를 신뢰해야 합니다. 이 버전은 시스템 설정을 자동 변경하지 않습니다. 본문 표시 한도·HAR 정확도·저장 범위는 유지보수 문서를 확인하세요.

소스에서 앱을 빌드하려면 `bash scripts/build-app.sh`, 설치용 DMG를 만들려면 Apple Silicon Mac에서 `bash scripts/build-dmg.sh`를 실행하세요.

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

## 현재 구현 상태

| 영역 | 상태 |
|---|---|
| 제품·기능·UX·복구·모듈 명세 | 문서화 |
| 설정 스키마와 예시 | 작성 및 자동 검증 |
| 프로젝트 등록·커스텀 명령·CA 주입·TLS 사전 검사 | CLI 참조 구현 |
| macOS SwiftUI 앱·실시간 트래픽 목록·상세·필터·출력 | MVP 구현 |
| 프로젝트 등록·Shell 명령 실행 화면 | MVP 구현 |
| XPC Helper·hosts 실제 변경·규칙 CRUD·인증서 수명주기 UI | 후속 구현 |
| 외부 Claude·Codex용 앱 MCP 연결 | stdio adapter·로컬 bridge·6개 도구 구현 |
| 캡처용 Chrome DevTools MCP | 전용 Chrome 프로필에 연결하고 Claude·Codex Desktop 및 CLI에서 사용 |
| 앱 내부 AI 패널·반복 테스트 UI | 후속 구현 |

설계 기준일: 2026-12-03. 개별 오픈소스 버전은 릴리스 준비 시 실제 검증한 태그와 SHA로 고정합니다. 설계상의 채택과 이미 설치·번들된 의존성을 혼동하지 않습니다.
