package android.bluetooth;
public class BluetoothGattDescriptor {
  public static final byte[] ENABLE_NOTIFICATION_VALUE = {1,0}; public static final byte[] ENABLE_INDICATION_VALUE = {2,0};
  private byte[] v;
  @Deprecated public byte[] getValue(){return v;} @Deprecated public boolean setValue(byte[] x){v=x;return true;}
}
