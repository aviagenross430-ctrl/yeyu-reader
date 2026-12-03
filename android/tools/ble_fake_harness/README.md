# BLE fake-stack harness (dev only, not part of the Gradle build)

Runs `DirectBluetoothManager` on a plain JVM against hand-written stand-ins for
the Android Bluetooth classes (`stubs/`), with a scripted fake GATT stack
(`Harness.kt`). It exercises the connect order (MTU -> discovery -> CCCD ->
0050 probe), status-133 retry, drops after setup, write serialization, busy
retries and MTU limits, on both the API 33+ and legacy call paths.

Limits: the stubs are written from the Android API, not taken from `android.jar`,
so a pass here proves the logic, not binary compatibility. Real BLE behaviour
still has to be confirmed on a device. Needs `kotlinc` (same version as the
project) and a JDK.

    ./run.sh /path/to/kotlinc/bin
