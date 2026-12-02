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
