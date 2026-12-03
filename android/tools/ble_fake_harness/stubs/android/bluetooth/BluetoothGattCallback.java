package android.bluetooth;
public abstract class BluetoothGattCallback {
  public void onConnectionStateChange(BluetoothGatt g,int status,int newState){}
  public void onServicesDiscovered(BluetoothGatt g,int status){}
  public void onMtuChanged(BluetoothGatt g,int mtu,int status){}
  public void onCharacteristicWrite(BluetoothGatt g,BluetoothGattCharacteristic c,int status){}
  public void onDescriptorWrite(BluetoothGatt g,BluetoothGattDescriptor d,int status){}
  @Deprecated public void onCharacteristicRead(BluetoothGatt g,BluetoothGattCharacteristic c,int status){}
  public void onCharacteristicRead(BluetoothGatt g,BluetoothGattCharacteristic c,byte[] v,int status){}
  @Deprecated public void onCharacteristicChanged(BluetoothGatt g,BluetoothGattCharacteristic c){}
  public void onCharacteristicChanged(BluetoothGatt g,BluetoothGattCharacteristic c,byte[] v){}
}
