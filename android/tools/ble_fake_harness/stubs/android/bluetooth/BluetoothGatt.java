package android.bluetooth;
import java.util.List;
public class BluetoothGatt implements BluetoothProfile {
  public static final int GATT_SUCCESS=0, GATT_FAILURE=257;
  public boolean discoverServices(){return true;} public List<BluetoothGattService> getServices(){return null;}
  public void disconnect(){} public void close(){} public boolean requestMtu(int mtu){return true;}
  public boolean readCharacteristic(BluetoothGattCharacteristic c){return true;}
  @Deprecated public boolean writeCharacteristic(BluetoothGattCharacteristic c){return true;}
  public int writeCharacteristic(BluetoothGattCharacteristic c, byte[] v, int t){return 0;}
  @Deprecated public boolean writeDescriptor(BluetoothGattDescriptor d){return true;}
  public int writeDescriptor(BluetoothGattDescriptor d, byte[] v){return 0;}
  public boolean setCharacteristicNotification(BluetoothGattCharacteristic c, boolean e){return true;}
}
