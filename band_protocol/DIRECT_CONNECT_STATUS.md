# Yeyu Direct Bluetooth 통합 현황 (Phase 2)

## 목표

기존 Xiaomi Wearable SDK 연결을 보존하면서 Android 네이티브 Bluetooth 전송 계층을 추가한다. 사용자는 Xiaomi SDK 또는 Direct Bluetooth 진단 경로를 선택할 수 있다.

## 구현된 기능

- 기존 Xiaomi SDK 연결 경로 보존
- 연결 방식 선택값 SharedPreferences 저장
- Android 12 이상 BLUETOOTH_SCAN / BLUETOOTH_CONNECT, 구버전 위치 권한 사용
- BLE 주변 기기 검색 및 광고 Service UUID / Manufacturer Data / RSSI 수집
- BLE GATT 연결 및 서비스/특성 목록 탐색
- Xiaomi FE95 서비스와 005E 수신 / 005F 송신 / 0050 probe 특성 후보 식별
- 가능한 RX 특성의 notification/indication 구독 시도
- Bluetooth Classic SPP RFCOMM 연결 시도 (SDP UUID polling, insecure/secure fallback, RFCOMM channel 5/1 fallback)
- BLE 수신 데이터 및 SPP 수신 데이터를 Base64 이벤트로 Flutter EventChannel에 전달
- 직접 연결 상태 조회, 연결 해제, 원시 바이트 송신 API 추가
- Flutter 화면에서 BLE GATT / Classic SPP 연결 및 서비스 구조 확인 가능
- Direct 경로는 기존 Xiaomi SDK 경로로 자동 폴백하지 않음

## 아직 구현되지 않은 기능 (중요)

다음 기능은 아직 구현 완료가 아니다.

- Redmi Watch 6 실기기에서 BLE GATT 및 SPP 연결 검증
- Redmi Watch 6 실기기에서 SDP UUID 및 RFCOMM 채널 fallback 동작 검증
- Xiaomi L1/SAR 세션 초기화 및 패킷 framing
- AuthKey 인증 또는 로컬 바인딩 실행
- 인증 키 저장/복원 및 키 수명주기 관리
- AES-CCM 세션 암호화 / 패킷 카운터 / 재전송·분할 처리
- AstroBox Core의 Xiaomi 엔진을 Android JNI/Rust FFI로 통합
- 기존 RPK system.interconnect 메시지 프로토콜에 인증된 세션 연결
- 기존 책 전송 상태 머신을 Direct transport로 연결

따라서 현재 Direct 경로는 실제 BLE GATT 또는 SPP 소켓을 열고 원시 바이트를 송수신할 수 있는 transport/diagnostic layer다. Xiaomi 인증이나 전자책 전송을 완료했다고 표시하지 않는다.

## Xiaomi GATT 식별 기준

AstroBox 공개 BtClassicSpp 구현을 참고해 FE95 서비스와 005E / 005F / 0050 특성 UUID suffix를 진단용 후보로 식별한다. 이는 Redmi Watch 6에서 확인된 결과가 아니라 프로토콜 탐색 기준이다. 실제 서비스/특성은 실기기에서 검증해야 한다.

## 검증 상태

- 기존 프로젝트 소스 구조 확인: 완료
- BLE scan 및 광고 메타데이터 수집: 코드 작성
- GATT 연결 및 서비스 탐색: 코드 작성
- Classic SPP RFCOMM 연결: 코드 작성
- 수신 이벤트 및 raw send API: 코드 작성
- Flutter Direct 연결 UI: 코드 작성
- Dart/Flutter analyzer: Flutter SDK 부재로 미실행
- Android Gradle build: Android SDK 부재로 미실행
- Redmi Watch 6 실기기 테스트: 미실행

## 다음 단계

1. Android 빌드 및 실제 기기 연결 테스트
2. GATT 서비스/특성 및 SPP SDP UUID/채널 확인
3. Xiaomi Core를 Android에서 구동할 JNI/Rust FFI adapter 설계
4. 로컬 바인딩 가능 여부(기기 verify_mode=AppLocal) 확인
5. 인증 후 RPK interconnect 메시지 브리지 및 BandBookTransfer 연결

## 라이선스

AstroBox-NG 관련 공개 소스는 AGPL-3.0 및 저장소별 추가 저작자 표시 조건을 포함한다. 이번 Phase 2 코드는 Android Bluetooth 플랫폼 API를 사용해 새로 작성했으며 AstroBox의 Kotlin/Rust 구현을 복사하지 않았다. 프로토콜 UUID 식별 규칙은 호환성 분석을 위한 참고 정보다. 향후 AstroBox 코드를 이식할 경우 각 저장소의 LICENSE와 추가 조건을 준수해야 한다.

## 실기기 테스트 절차

1. Android 앱에서 밴드 책 전송 화면을 연다.
2. 연결 방식을 `Direct Bluetooth`로 변경한다.
3. `주변 BLE 기기 검색`을 눌러 권한을 허용한다.
4. Redmi Watch 6으로 보이는 기기에서 `BLE GATT 연결`을 실행한다.
5. 성공하면 서비스 UUID와 특성 UUID/속성이 화면에 표시된다.
6. BLE가 실패하거나 Xiaomi GATT 서비스가 확인되지 않으면 같은 기기에서 `Classic SPP 연결`도 별도로 시도한다.
7. 연결 결과와 GATT 서비스/특성 목록, 오류 문구를 기록한다.

주의: 이 진단 빌드에서 원시 바이트 송신 API는 통신 계층 점검용이다. 인증되지 않은 임의 패킷을 보내지 않는다. Xiaomi 세션 인증이 연결되기 전에는 책 전송 기능을 사용하지 않는다.

## Phase 2b/3 갱신: GATT 안정화와 AuthKey 수동 인증 브리지

### 추가된 것

- Kotlin GATT 안정화 (`DirectBluetoothManager`, `GattOperationQueue`, `BleLinkPolicy`)
  - 연결 순서: 기기 확보(스캔 캐시/주소 필터 스캔) → connect(즉시 실패 시 1회 재시도) → MTU 247 요청 → 서비스 검색 → CCCD → 0050 probe 읽기 → 준비 완료
  - 모든 읽기/쓰기/CCCD를 큐로 직렬화 (busy 재시도, 쓰기 간 12ms 간격, 타임아웃)
  - 연결 후 nonzero status로 끊겨도 `disconnected` 이벤트 전달 (기존에는 누락)
  - 알림은 005E, 쓰기는 005F를 우선 (AstroBox 방향), 속성으로 검증
  - MTU 한도를 넘는 프레임은 `payload_exceeds_mtu`로 거절 (분할하지 않음)
- Rust 세션 (`rust/src/band_direct`, frb 표면은 `rust/src/api/band_direct.rs`)
  - Core의 `create_device`를 AuthKey로 구동하고, `sender`를 Dart를 거쳐 Kotlin 쓰기에 연결
  - 쓰기 결과를 되돌려 받아 SAR 계층이 쓰기 실패를 실패로 인식
  - 실패를 `auth_key_mismatch` / `watch_rejected(code)` / `link_reset` / `write_failed` / `transport_closed` / `timeout`으로 분류
  - AuthKey는 hex 32자로 엄격히 정규화 (Core 파서가 `+`를 받아들이는 점 방어), 로그/Debug에 노출하지 않음
- Dart (`lib/services/band_direct/`)
  - `BandDirectBridge`: 수신 `data` 이벤트를 순서대로 `on_packet`에, Rust 송신 프레임을 순서대로 Kotlin에
  - AuthKey 보관은 Secure Storage (기기별), 성공 시에만 저장
  - Direct 카드에 AuthKey 입력칸. 비워 두면 기존 전송 계층 진단 경로 그대로
- `BandBookLink.directEvents`를 공유 스트림으로 변경 (플랫폼 싱크가 하나뿐이라 구독자가 둘이면 서로를 끊음)

### 검증 상태

- Rust: Core 연동 포함 단위/통합 테스트 통과 (단, 시계 쪽 핸드셰이크를 흉내 내는 테스트는 없음). CI와 같은 방식의 `rustfmt --check --edition 2021`과 `clippy -D warnings`(Rust 1.97) 통과. CI는 1.99.1이라 새 린트가 더 걸릴 수 있음
- Kotlin: 순수 로직 JUnit + 가짜 GATT 스택 시나리오(`android/tools/ble_fake_harness`) 통과. 실제 `android.jar` 대상 컴파일과 Gradle 빌드는 미실행
- Dart: Flutter 대신 최소 스텁 패키지를 두고 실제 Dart 3.14로 `dart analyze --fatal-infos`(flutter_lints 규칙 근사)와 신규 테스트 27개 실행. 이 과정에서 `StreamSubscription<void>` 타입 오류를 찾아 고침. `band_book_page.dart`(Material 위젯)는 분석하지 못해 문법만 확인
- frb 코드 생성: 실제 코드 생성기와 실제 `dart format`으로 재생성했고, 기존 생성물과의 차이는 추가분(콘텐츠 해시, 함수 ID 포함)뿐임. `dart fix` 단계는 pub 패키지를 받을 수 없어 실행하지 못함
- Redmi Watch 6 실기기: 미실행

### 실기기에서 가장 먼저 볼 것

1. `logcat -s YeyuBle`: MTU 값, probe 읽기 결과, status 133 재시도 여부
2. SAR 버전(기본 2)이 이 모델에 맞는지. 맞지 않으면 인증이 `link_reset`/`timeout`으로 끝날 수 있음
3. BLE에서 장치 종류를 iOS로 보고하는 Core 기본값(`force_android=false`)이 이 시계에서 통하는지
4. 알림(005E)·쓰기(005F) 방향과 `characteristicSelection`에 찍히는 속성값

### 아직 하지 않은 것

- 로컬 바인딩 (AuthKey 수동 입력이 먼저, 로컬 바인딩은 `verify_mode == AppLocal`인 기기에서만 가능)
- 인증 후 RPK `system.interconnect` 연결(`resource.quick_app_list` → `thirdparty.send_message`)과 책 전송 상태 머신 연결
- 인증 전에 시계가 먼저 보낸 패킷의 보관/재생 (AstroBox와 동일하게 현재는 버려짐)
