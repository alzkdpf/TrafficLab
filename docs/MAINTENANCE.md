# 개발과 유지보수

## 현재 실행 가능한 범위

네이티브 macOS 앱은 프로젝트 등록·편집, 커스텀 Shell 명령, 런타임 CA·프록시 주입 검사, 실시간 호출 목록, 검색·메서드·상태 필터, 요청·응답 inspector, JSON·HAR·CSV 내보내기, macOS 인쇄·PDF 저장을 제공하는 개발용 MVP다. mitmproxy는 별도 프로세스다. hosts 변경·규칙 편집·AI·Chrome 자동화는 명세 단계이며 현재 UI에 완료 기능으로 노출하지 않는다.

이 개발 버전은 코드 서명·공증을 완료한 일반 사용자 배포판이 아니다. Python·mitmdump 의존성과 로컬 실행 경로가 필요하다. 앱과 참조 코드는 OS의 hosts·프록시·인증서 신뢰를 자동 변경하지 않는다. 프로젝트 실행은 scoped env 주입으로 검사하며 Chrome 등 외부 앱은 별도로 프록시와 CA 신뢰를 설정해야 한다.

## 개발 시작

필요한 도구는 Swift/Command Line Tools, Python 3, mitmproxy 12.3.0이다. 엔진 설치에는 해당 릴리스가 지원하는 Python이 필요하며 검증은 Python 3.14로 수행한다. macOS의 Python 유무를 가정하지 않고 설정에서 실제 경로를 선택한다.

```sh
bash scripts/build-app.sh
```

최초 엔진 설치는 `bash scripts/setup-engine.sh`로 프로젝트 전용 `.runtime`을 준비한다. 생성된 `TrafficLab.app`을 열고 엔진 설정에서 mitmdump와 Python 3 경로를 선택한다. `.runtime`을 준비한 개발 환경에서는 인접한 실행 파일을 자동 탐색한다. `캡처 시작` 후 프로젝트를 등록하고 실행한다. 포트가 사용 중이면 로그에 bind 오류가 나타나며 엔진 설정에서 변경할 수 있다.

이 Mac의 기본 CLT 27.x SDK는 SwiftUI State macro plugin이 누락되어 있으므로 build script가 설치된 26.5 SDK를 선택한다. 다른 개발 환경은 SDK 탐색을 해당 toolchain에 맞게 조정한다. native test script는 CLT의 Swift Testing framework 탐색 경로를 추가한다. private framework·다운로드된 toolchain에 의존하지 않는다.

### 테스트

```sh
bash scripts/test-native.sh
cd reference
python3 -m unittest discover -s tests -v
```

실제 HTTPS 검증은 `TRAFFICLAB_MITMDUMP`에 mitmdump 절대 경로를 지정하고 테스트를 실행한다. jsonschema가 있는 개발 환경에서는 canonical schema와 예시도 검증한다. 엔진·jsonschema가 없으면 관련 테스트는 skip되므로 skip된 결과를 전체 통과로 보고하지 않는다. TLS 테스트는 임시 CA·임시 포트만 사용하며 인터넷·시스템 신뢰 변경 없이 실행한다.

```sh
TRAFFICLAB_MITMDUMP=/absolute/path/to/mitmdump python3 -m unittest discover -s tests -v
```

CLI는 화면을 대체하는 제품 interface가 아니라 앱 내부 런처와 진단용이다.

```sh
python3 -m trafficlab validate ../examples/project.json
python3 -m trafficlab plan ../examples/project.json --command custom
python3 -m trafficlab register ../examples/project.json --registry /tmp/trafficlab-registry.json
```

독립적으로 프록시를 준비하는 경우 아래의 경로들을 로컬 작업 디렉터리로 치환한다. 엔진 confdir은 다른 앱의 기본 `~/.mitmproxy`와 섞지 않는다.

```sh
mitmdump --listen-host 127.0.0.1 --listen-port 8899 \
  --set confdir=/absolute/path/to/private-confdir \
  --set connection_strategy=lazy --set upstream_cert=false \
  -s /absolute/path/to/reference/desktop_addon.py
```

## 문제별 진입점

| 증상 | 먼저 볼 곳 | 확인 내용 |
|---|---|---|
| 호출이 안 보임 | App/Models.swift startCapture·receive, desktop_addon.py | 엔진 준비·포트·실제 프록시 지정·NDJSON decoding |
| 검색·필터 결과 이상 | AppModel.filtered, InspectorTests | 검색·method·status의 AND 조건 |
| 내보내기 누락 | FlowExporter.swift, InspectorTests | 전체 데이터가 아닌 현재 필터 기준인지·본문 잘림 메타데이터 |
| CA 검사 실패 | reference/trafficlab/launcher.py | CA 공개 파일·bundle·런타임 path·proxy·version |
| 명령을 못 찾음 | config.plan, 프로젝트 runtime 설정 | GUI PATH와 사용자 셸 PATH 차이·절대 경로 |
| 명령 종료 후 자식 남음 | launcher.stop_group, SIGTERM handler | process group·daemonize 여부 |
| 프로젝트 등록 손실 | AppModel.save·projects.json | atomic write·권한·decode 오류 |
| UI 표시되나 engine 실패 | 엔진 로그 | mitmdump 경로·Python 호환성·addon import·사용 중 포트 |

한 수정에 문서·스키마·오류 코드·관련 테스트를 함께 검토한다. HTTP 엔진 내부 수정과 UI 변경을 한 PR에서 섞지 않는다. 가능한 한 adapter 또는 application service 단위로 리뷰한다. 테스트는 조건과 관찰 결과를 검증하며 구현 함수의 단순 복사본을 만들지 않는다.

## 데이터와 출력의 한계

MVP는 호출을 메모리에 최대 10,000건 유지하며 초과 시 가장 오래된 항목을 제거하고 상태를 표시한다. 지속 캡처·과거 검색은 후속 GRDB 저장소로 구현한다. 앱을 종료하면 수집 목록은 사라지므로 필요한 호출은 출력 메뉴에서 내보낸다.

상세 본문은 각 방향 64 KiB로 제한한다. 8 MiB 이상 엔진 스트리밍 본문은 수집되지 않을 수 있다. Authorization·Cookie 등의 민감 헤더는 수집 시 마스킹한다. URL·본문은 자동 완전 마스킹하지 않으므로 내보내기 화면에 이를 표시한다. JSON은 잘림·미수집 플래그를 보존한다. HAR는 inspector snapshot이며 packet capture·wire replay fidelity를 보장하지 않는다. timing은 합계 기반 근삿값임을 확장 필드로 표시한다.

CSV는 표 형식 메타데이터만 출력한다. spreadsheet formula injection을 피하도록 시작 문자를 보호하고 RFC 스타일 quoting을 적용한다. 인쇄는 현재 필터 목록을 대상으로 macOS print dialog를 열며 PDF 저장을 선택할 수 있다.

## 복구 설계

출시 앱의 HostService는 preview→journal→apply→verify→commit을 따른다. crash 후 committed가 아닌 transaction을 찾아 현재 파일 해시와 비교한다. 앱이 만든 블록이 그대로인 경우만 자동 원복하고 외부 변경이 있으면 diff를 표시한다. 전체 hosts 파일을 과거 백업으로 덮어쓰지 않는다.

시스템 프록시도 network service ID·기존 값·적용 값을 저장하고 현재 값이 앱이 적용한 값인지 확인한 뒤 복원한다. 사용자·VPN·다른 도구가 바꿨으면 해당 값을 보존한다. engine crash는 실행을 stop하고 UI 상태를 failed로 바꾼다. PID 숫자만 저장해 재시작 후 무조건 kill하지 않으며 process start time·실행 파일·소유 run을 검증한다.

DB migration은 fixture 복사본을 사용해 이전 버전→현재 버전을 검증한다. 새 schema에서 구 앱을 열려 하면 읽기 전용 진단과 복원 경로를 보여준다. 삭제는 run metadata와 blob refcount를 transaction으로 처리하고 중단된 GC는 다음 시작에 재개한다.

## 업데이트 정책

mitmproxy·MCP·AI CLI는 각각 pinned version과 capability test를 가진다. upstream stable 변경을 매달 검토하고 보안 관련 변경은 별도 우선순위로 처리한다. 자동으로 런타임의 `latest`를 설치하지 않는다. 버전 bump PR에는 protocol·CA·HTTP/2·stream·abort·schema·export·실제 서명 앱 smoke test를 포함한다.

엔진은 이전 정상 버전도 rollback 가능하게 보관하되 데이터 schema와 CA rotation은 별도 변경으로 수행한다. 앱→Helper API 버전 불일치에서는 hosts·시스템 변경을 차단한다. 인증서 개인키·traffic body·token을 diagnostic bundle에 기본 포함하지 않는다.

## 출시 전 남은 단계

| 단계 | 작업 | 통과 기준 |
|---|---|---|
| MVP 안정화 | native UI smoke·출력·실행 중지·로그 | 실제 Mac에서 요청 수집→필터→상세→export 전체 흐름 |
| 프로젝트 확장 | 여러 명령, argv editor, Keychain secret, PTY | 여러 서비스·명령 승인·프로세스 정리 검증 |
| 시스템 환경 | signed Helper·hosts·CA 신뢰 UX | 외부 편집·강제 종료·재부팅 복원 시나리오 |
| 규칙 | versioned DSL·실시간 적용·diff | 동일 seed 재현·충돌·큰 본문 실패 검증 |
| 저장 | GRDB·blob·보존 정책 | 100,000건·손상·migration·디스크 부족 검증 |
| 통합 | MCP·AI Provider·Chrome Driver | 같은 서비스 권한 검사·20회 반복·evidence 검증 |
| 배포 | managed runtime·SBOM·서명·공증·Sparkle | 깨끗한 지원 OS에서 설치·업데이트·제거 검증 |

성능 수치는 출시 목표로 10,000행 목록의 UI 응답 p95 100ms 미만, 지원 텍스트 트래픽에서 규칙 없음 프록시 추가 지연 p95 20ms 미만을 둔다. 아직 측정한 수치가 아니며 하드웨어·payload·동시성·측정 방법을 함께 기록한 뒤 확정한다.

## macOS 폴더 권한

Documents 안의 외부 개발 엔진·프로젝트를 앱이 읽을 때 macOS가 문서 폴더 접근을 요청할 수 있다. 앱은 이 OS 승인을 우회하거나 TCC 데이터베이스를 수정하지 않는다. 승인 대기 중 엔진은 준비되지 않은 상태로 표시하고 15초 후 원인 안내를 제공한다. 출시 패키지는 외부 개발 venv 대신 앱에 포함된 runtime을 사용하고 프로젝트 폴더는 NSOpenPanel과 필요한 bookmark로 연결한다. 권한이 거절되면 사용자 명령을 시작하지 않고 설정 위치·재시도 경로를 제공한다.

## v0.1 작업 범위

호출 buffer는 현재 앱 workspace에서 공유하며 아직 project/run별 영속 저장소로 분리하지 않았다. 프로젝트 전환 전에 필요한 호출을 내보내고 목록을 지운다. 새 프로젝트 등록·수정은 캡처를 중지한 상태에서 수행하는 것을 운영 기준으로 한다. 다음 안정화 단계에서 캡처 lease와 프로젝트 전환을 서비스 계층에서 강제하고 buffer의 project/run scope를 명시한다.

## 변경 후 점수 평가

기능 개발과 버그 수정 뒤 저장소 루트에서 `python3 scripts/evaluate.py`를 실행한다. Swift 앱 검사 30점, Python 계약·MCP 검사 20점, 실제 TLS 통합 검사 25점, 응답 규칙 재현 25점이다. 실패·스킵·실행 불가 검사는 0점이며 만점일 때만 종료 코드 0을 반환한다. 기본값은 프로젝트의 `.runtime`이다. 필요한 경우 `TRAFFICLAB_EVAL_PYTHON`과 `TRAFFICLAB_MITMDUMP`로 실행 파일을 지정한다.

`.trafficlab-eval/latest.json`에 최근 점수, `.trafficlab-eval/failures.json`에 검사별 실패 횟수와 최근 실패·통과 시각을 저장한다. 통과하면 연속 실패 횟수를 초기화한다. 스킵이나 실행 불가 상태는 연속 실패 횟수를 바꾸지 않는다. 같은 검사가 두 번 연속 실패하면 고성능 모델 검토 표시와 재현 명령을 출력한다. 평가기는 모델을 직접 호출하지 않는다. 검사 출력과 캡처 본문은 이력에 저장하지 않는다. 화면 상호작용은 별도로 확인한다.
