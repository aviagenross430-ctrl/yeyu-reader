package android.bluetooth;
import java.util.*;
public class BluetoothGattService { private final UUID u; private final List<BluetoothGattCharacteristic> c;
  public BluetoothGattService(UUID u, List<BluetoothGattCharacteristic> c){this.u=u;this.c=c;}
  public UUID getUuid(){return u;} public List<BluetoothGattCharacteristic> getCharacteristics(){return c;} }
