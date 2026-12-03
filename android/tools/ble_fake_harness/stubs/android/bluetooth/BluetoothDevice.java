package android.bluetooth;
import android.content.Context; import android.os.ParcelUuid;
public class BluetoothDevice {
  public static final int TRANSPORT_LE = 2;
  private final String addr; public BluetoothDevice(String a){addr=a;}
  public String getAddress(){return addr;} public String getName(){return "fake";}
  public ParcelUuid[] getUuids(){return null;} public boolean fetchUuidsWithSdp(){return true;}
  public BluetoothGatt connectGatt(Context c, boolean auto, BluetoothGattCallback cb){return null;}
  public BluetoothGatt connectGatt(Context c, boolean auto, BluetoothGattCallback cb, int transport){return null;}
  public BluetoothSocket createRfcommSocketToServiceRecord(java.util.UUID u) throws java.io.IOException {return null;}
  public BluetoothSocket createInsecureRfcommSocketToServiceRecord(java.util.UUID u) throws java.io.IOException {return null;}
}
