model LandSubsidence

global {

    // ===== DEM =====
    grid_file dem_file <- file("../includes/map/dem.asc");
    field terrain <- field(dem_file);
    geometry shape <- envelope(dem_file);

    // tất cả điểm của field (để lặp nhanh)
    list<point> pts <- terrain points_in shape;

    // ===== field trạng thái =====
    field subs   <- field(terrain.columns, terrain.rows); // mm: lún tích lũy
    field ground <- field(terrain.columns, terrain.rows); // m : địa hình sau lún

    // ===== danh sách "hố sụt" đang hoạt động =====
    list<point> sink_centers <- [];
    list<float> sink_radii   <- [];
    list<float> sink_rates   <- [];

    // ===== tham số =====
    float default_click_m <- -0.2;  // Unity gửi 0 thì lún 0.2m
    float default_radius  <- 30.0;  // m
    float mm_to_m(float v) { return v / 1000.0; }

    // ===== trạng thái điều khiển từ Unity (giai đoạn 4) =====
    bool is_paused <- false;

    // monitor
    float mean_subs_cm <- 0.0;
    float max_subs_cm  <- 0.0;

    init {

        // khởi tạo field
        loop p over: pts {
            subs[p]   <- 0.0;
            ground[p] <- terrain[p];
        }

        // tạo agent network để nghe Unity
        create UnityLink number: 1;

        write "GAMA(global): init done. Click = tạo hố sụt vĩnh viễn.";
    }

    // ===== được Unity gọi khi click =====
    action add_sink(float x, float y, float delta_m, float radius_m) {

        float use_m <- delta_m;
        if (use_m = 0.0) { use_m <- default_click_m; }

        // luôn đảm bảo là lún xuống (âm)
        if (use_m > 0.0) {
            use_m <- use_m * (-1.0);
        }

        // mm/step luôn dương
        float rate_mm <- abs(use_m) * 1000.0;

        if (radius_m <= 0.0) { radius_m <- default_radius; }

        point c <- {x, y};

        // click đâu tạo hố đó
        sink_centers <- sink_centers + [c];
        sink_radii   <- sink_radii   + [radius_m];
        sink_rates   <- sink_rates   + [rate_mm];

        write "GAMA(global): new sink at (" + x + "," + y + "), r=" + radius_m + ", rate=" + rate_mm + " mm/step";
    }

    // ===== mỗi bước: áp tất cả hố =====
    reflex evolve {

        // nếu đang pause thì không cộng lún, chỉ cập nhật monitor
        if (is_paused) {
            float s0 <- 0.0;
            float m0 <- -1e9;
            loop p over: pts {
                s0 <- s0 + subs[p];
                if (subs[p] > m0) { m0 <- subs[p]; }
            }
            mean_subs_cm <- (s0 / (length(pts))) / 10.0;
            max_subs_cm  <- m0 / 10.0;
        }
        else {

            int n_sinks <- length(sink_centers);

            if (n_sinks > 0) {

                loop p over: pts {

                    float total_mm <- 0.0;

                    loop i from: 0 to: n_sinks - 1 {
                        point c  <- sink_centers[i];
                        float r  <- sink_radii[i];
                        float sp <- sink_rates[i];   // mm/step

                        // quick reject
                        if ((abs(p.x - c.x) <= r) and (abs(p.y - c.y) <= r)) {
                            float d <- p distance_to c;
                            if (d <= r) {
                                float k <- 1.0 - (d / r);
                                if (k < 0.0) { k <- 0.0; }
                                total_mm <- total_mm + sp * k;
                            }
                        }
                    }

                    if (total_mm > 0.0) {
                        subs[p]   <- subs[p] + total_mm;
                        ground[p] <- terrain[p] - subs[p];
                    }
                }
            }

            // cập nhật monitor sau khi tính
            float s2 <- 0.0;
            float m2 <- -1e9;
            loop p over: pts {
                s2 <- s2 + subs[p];
                if (subs[p] > m2) { m2 <- subs[p]; }
            }
            mean_subs_cm <- (s2 / (length(pts))) / 10.0;
            max_subs_cm  <- m2 / 10.0;
        }
    }

}


// =======================================================
//  AGENT MẠNG: nhận từ Unity + đẩy dữ liệu lên Unity
// =======================================================
species UnityLink skills: [network] {

    string ws_name <- "unity";

    init {
        // kết nối tới Unity server
        do connect to: "localhost"
            protocol: "websocket_client"
            port: 6868
            with_name: ws_name
            force_network_use: true
            raw: true;

        write "GAMA(UnityLink): connected to ws://localhost:6868";

        // gửi shape để Unity tự scale
        string info <- "SHAPE," + world.shape.location.x + "," + world.shape.location.y
                       + "," + world.shape.width + "," + world.shape.height;
        do send to: ws_name contents: info;
    }

    // đọc liên tục các message Unity gửi xuống
    reflex receive when: has_more_message() {
        loop while: has_more_message() {
            message mm <- fetch_message();
            string txt <- string(mm.contents);
            write "GAMA(UnityLink): recv -> " + txt;
            do process_message(txt);
        }
    }

    // đẩy dữ liệu mô phỏng lên Unity mỗi bước
    // CHỈ gửi khi không pause
    reflex push_ground {
        if (ws_name != nil and (not world.is_paused)) {
            point p <- one_of(world.pts);
            float h <- world.ground[p];
            string msg <- "HEIGHT," + p.x + "," + p.y + "," + h;
            do send to: ws_name contents: msg;
        }
    }

    // xử lý mọi message từ Unity
    action process_message(string msg) {

        if (msg = nil or length(msg) = 0) { return; }

        // ====== TÁCH CHUỖI THỦ CÔNG (KHÔNG DÙNG split:) ======
        list<string> parts <- [];
        string cur <- "";

        loop ch over:list(msg) {
            if (ch = ",") {
                parts <- parts + [cur];
                cur <- "";
            } else {
                cur <- cur + ch;
            }
        }
        parts <- parts + [cur];
        // ====== HẾT TÁCH CHUỖI ======

        // 1) nếu chỉ có 1 phần → coi như lệnh (PAUSE / RESUME / STATUS)
        if (length(parts) = 1) {
            string cmd <- parts[0];

            if (cmd = "PAUSE") {
                ask world { is_paused <- true; }
                if (ws_name != nil) {
                    do send to: ws_name contents: "ACK_CMD,PAUSE";
                }
                write "GAMA(UnityLink): simulation paused by Unity";
                return;
            }

            if (cmd = "RESUME") {
                ask world { is_paused <- false; }
                if (ws_name != nil) {
                    do send to: ws_name contents: "ACK_CMD,RESUME";
                    // gửi luôn 1 frame sau khi resume để Unity cập nhật ngay
                    point p0 <- one_of(world.pts);
                    float h0 <- world.ground[p0];
                    string msg0 <- "HEIGHT," + p0.x + "," + p0.y + "," + h0;
                    do send to: ws_name contents: msg0;
                }
                write "GAMA(UnityLink): simulation resumed by Unity";
                return;
            }

            if (cmd = "STATUS") {
                bool st <- world.is_paused;
                if (ws_name != nil) {
                    do send to: ws_name contents: "ACK_CMD,STATUS," + st;
                }
                return;
            }

            // không nhận dạng được thì thôi
            return;
        }

        // 2) nếu >= 4 phần → coi như click tạo hố (như giai đoạn 3)
        if (length(parts) >= 4) {

            float gx       <- float(parts[0]);
            float gy       <- float(parts[1]);
            float delta_m  <- float(parts[2]);
            float radius_m <- float(parts[3]);

            // gọi vào global để tạo hố mới
            ask world {
                do add_sink(gx, gy, delta_m, radius_m);
            }

            // phản hồi cho Unity: gửi đủ 5 trường để Unity parse được
            string ack <- "ACK," + gx + "," + gy + "," + abs(delta_m) + "," + cycle;
            do send to: ws_name contents: ack;
        }
    }

}


// =======================================================
//  EXPERIMENT
// =======================================================
experiment subsidence type: gui {

    parameter "Default click (m)" var: default_click_m min: -1.0 max: 0.0 step: 0.05;
    parameter "Default radius (m)" var: default_radius min: 1.0 max: 200.0 step: 1.0;

    output {
        display d type: 3d {

            camera "oblique" location: {shape.width * 0.25, -shape.height * 0.9, shape.height * 0.9}
                                 target: {shape.width * 0.5, shape.height * 0.5, 0.0};
            camera "topdown" location: {shape.width * 0.5, shape.height * 0.5, shape.height * 1.2}
                                 target: {shape.width * 0.5, shape.height * 0.5, 0.0};

            mesh ground
                scale: 0.2
                triangulation: true
                color: palette([#saddlebrown, #darkgreen, #green])
                smooth: true;
        }

        monitor "Mean subsidence (cm)" value: mean_subs_cm;
        monitor "Max subsidence (cm)" value: max_subs_cm;
    }
}
