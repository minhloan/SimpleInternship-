using System;
using System.Globalization;
using UnityEngine;
using WebSocketSharp;
using WebSocketSharp.Server;

public class GamaWsUnityHost : MonoBehaviour
{
    [Header("WebSocket Server")]
    public int port = 6868;
    public bool autoStart = true;

    [Header("Mapping")]
    public bool autoCalibrate = true;
    public Vector2 unityPlaneSize = new Vector2(10f, 10f);

    private Vector2 gamaOrigin = Vector2.zero;
    private Vector2 gamaSize = new Vector2(1000f, 1000f);
    private Vector2 scale = Vector2.one;
    private bool isCalibrated = false;

    [Header("Click payload")]
    public float clickSubsidenceMeters = -0.2f;
    public float clickRadiusMeters = 30f;

    [Header("Debug UI (optional)")]
    public UnityEngine.UI.Text ackLabel;

    private WebSocketServer server;
    private Camera mainCam;

    private static GamaWsUnityHost _instance;
    public static GamaWsUnityHost Instance => _instance;

    private void Awake()
    {
        _instance = this;
        mainCam = Camera.main;
    }

    private void Start()
    {
        if (autoStart)
        {
            StartServer();
        }
    }

    private void OnDestroy()
    {
        if (server != null)
        {
            server.Stop();
            server = null;
        }
    }

    public void StartServer()
    {
        server = new WebSocketServer(port);
        server.AddWebSocketService<GamaSocketBehaviour>("/");
        server.Start();
        Debug.Log("[GamaWsUnityHost] WS server started on ws://localhost:" + port);
    }

    private void Update()
    {
#if ENABLE_LEGACY_INPUT_MANAGER
        // click để tạo hố lún
        if (Input.GetMouseButtonDown(0))
        {
            SendClickToGama();
        }

        // ===== giai đoạn 4: gửi lệnh điều khiển =====
        if (Input.GetKeyDown(KeyCode.P))
        {
            SendCommandToGama("PAUSE");
        }
        if (Input.GetKeyDown(KeyCode.R))
        {
            SendCommandToGama("RESUME");
        }
#endif
    }

    private void SendClickToGama()
    {
        if (server == null) return;
        if (mainCam == null) return;

        Ray ray = mainCam.ScreenPointToRay(Input.mousePosition);
        if (Physics.Raycast(ray, out RaycastHit hit))
        {
            Vector3 world = hit.point;

            float gx = world.x;
            float gy = world.z;

            if (autoCalibrate && isCalibrated)
            {
                gx = world.x * scale.x + gamaOrigin.x;
                gy = world.z * scale.y + gamaOrigin.y;
            }

            string msg = string.Format(CultureInfo.InvariantCulture,
                "{0},{1},{2},{3}",
                gx, gy, clickSubsidenceMeters, clickRadiusMeters);

            Broadcast(msg);
            Debug.Log("[GamaWsUnityHost] Sent to GAMA: " + msg);
        }
    }

    // ===== hàm giai đoạn 4: gửi lệnh text sang GAMA =====
    public void SendCommandToGama(string cmd)
    {
        if (server == null) return;
        if (string.IsNullOrEmpty(cmd)) return;

        Broadcast(cmd);
        Debug.Log("[GamaWsUnityHost] Sent CMD to GAMA: " + cmd);
    }

    // GAMA gửi sang Unity
    public void HandleInbound(string msg)
    {
        if (string.IsNullOrEmpty(msg))
            return;

        if (msg.StartsWith("SHAPE"))
        {
            var parts = msg.Split(',');
            if (parts.Length >= 5)
            {
                float ox = float.Parse(parts[1], CultureInfo.InvariantCulture);
                float oy = float.Parse(parts[2], CultureInfo.InvariantCulture);
                float w = float.Parse(parts[3], CultureInfo.InvariantCulture);
                float h = float.Parse(parts[4], CultureInfo.InvariantCulture);

                gamaOrigin = new Vector2(ox, oy);
                gamaSize = new Vector2(w, h);

                if (autoCalibrate)
                {
                    scale = new Vector2(
                        gamaSize.x / Mathf.Max(0.0001f, unityPlaneSize.x),
                        gamaSize.y / Mathf.Max(0.0001f, unityPlaneSize.y)
                    );
                    isCalibrated = true;
                }

                Debug.Log($"[GamaWsUnityHost] Calibrated: origin={gamaOrigin}, size={gamaSize}, scale={scale}");
            }
            return;
        }

        if (msg.StartsWith("ACK_CMD"))
        {
            Debug.Log("[GamaWsUnityHost] Command ACK: " + msg);
            if (ackLabel != null)
                ackLabel.text = msg;
            return;
        }

        if (msg.StartsWith("ACK"))
        {
            var parts = msg.Split(',');
            if (parts.Length >= 5)
            {
                float x = float.Parse(parts[1], CultureInfo.InvariantCulture);
                float y = float.Parse(parts[2], CultureInfo.InvariantCulture);
                float subs = float.Parse(parts[3], CultureInfo.InvariantCulture);
                int tick = int.Parse(parts[4], CultureInfo.InvariantCulture);

                Debug.Log($"[GamaWsUnityHost] Recv ACK from GAMA: ({x},{y}) subs={subs} tick={tick}");

                if (ackLabel != null)
                    ackLabel.text = $"ACK #{tick}\nX:{x:F1} Y:{y:F1}\nSubs:{subs:F3} m";
            }
            else
            {
                Debug.Log("[GamaWsUnityHost] Recv short ACK: " + msg);
            }
            return;
        }

        if (msg.StartsWith("HEIGHT"))
        {
            var parts = msg.Split(',');
            if (parts.Length >= 4)
            {
                float gx = float.Parse(parts[1], CultureInfo.InvariantCulture);
                float gy = float.Parse(parts[2], CultureInfo.InvariantCulture);
                float height = float.Parse(parts[3], CultureInfo.InvariantCulture);

                Vector3 unityPos = new Vector3(gx, 0f, gy);
                if (autoCalibrate && isCalibrated)
                {
                    float ux = (gx - gamaOrigin.x) / scale.x;
                    float uz = (gy - gamaOrigin.y) / scale.y;
                    unityPos = new Vector3(ux, 0f, uz);
                }

                UpdateHeightFromGama(unityPos, height);
            }
            return;
        }

        Debug.Log("[GamaWsUnityHost] Recv (unhandled): " + msg);
    }

    private void UpdateHeightFromGama(Vector3 unityPos, float height)
    {
        Debug.Log($"[GamaWsUnityHost] HEIGHT update at {unityPos} -> {height}");
        // chỗ này bạn gắn vào terrain thực tế
    }

    public void Broadcast(string msg)
    {
        if (server == null) return;
        server.WebSocketServices["/"].Sessions.Broadcast(msg);
    }
}

public class GamaSocketBehaviour : WebSocketBehavior
{
    protected override void OnMessage(MessageEventArgs e)
    {
        if (GamaWsUnityHost.Instance != null)
        {
            GamaWsUnityHost.Instance.HandleInbound(e.Data);
        }
    }

    protected override void OnOpen()
    {
        Debug.Log("[GamaSocketBehaviour] GAMA connected: " + ID);
    }

    protected override void OnClose(CloseEventArgs e)
    {
        Debug.Log("[GamaSocketBehaviour] GAMA disconnected: " + ID);
    }
}
