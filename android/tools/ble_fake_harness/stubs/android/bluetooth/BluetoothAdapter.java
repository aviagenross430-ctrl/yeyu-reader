package android.bluetooth;
public class BluetoothAdapter {
  public static boolean checkBluetoothAddress(String a){return true;}
  public boolean isEnabled(){return true;}
  public boolean isDiscovering(){return false;}
  public boolean cancelDiscovery(){return true;}
  public android.bluetooth.le.BluetoothLeScanner getBluetoothLeScanner(){return null;}
  public BluetoothDevice getRemoteDevice(String a){return null;}
}
