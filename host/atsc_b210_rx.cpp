// Host side of the FPGA ATSC receiver: load the image, tune, forward the transport stream to UDP.
//   g++ -O2 -std=c++17 atsc_b210_rx.cpp -o atsc_b210_rx -luhd
//   ./atsc_b210_rx --fpga ../build/usrp_b210_atsc.bin [--freq 479e6] [--gain 36] [--port 1234] [--secs 0]
//                  [--ts out.ts] [--raw out.sc16]     (--raw: receiver off, record 21.524476 MSps sc16 instead)
#include <uhd/usrp/multi_usrp.hpp>
#include <uhd/types/wb_iface.hpp>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <map>
#include <string>
#include <vector>

static volatile std::sig_atomic_t stop = 0;

int main(int argc, char** argv)
{
    std::map<std::string, std::string> a{{"--freq", "479e6"}, {"--gain", "36"}, {"--port", "1234"}, {"--secs", "0"}};
    for (int i = 1; i + 1 < argc; i += 2) a[argv[i]] = argv[i + 1];
    if (!a.count("--fpga")) { fprintf(stderr, "--fpga <usrp_b210_atsc.bin> is required\n"); return 2; }
    const double rate = 2 * 4.5e6 / 286 * 684;           // two samples per 8VSB symbol
    const bool raw = a.count("--raw");

    auto usrp = uhd::usrp::multi_usrp::make("type=b200,enable_user_regs,fpga=" + a["--fpga"] +
                                            ",master_clock_rate=" + std::to_string(rate));
    usrp->set_rx_rate(rate);
    usrp->set_rx_freq(uhd::tune_request_t(std::stod(a["--freq"])));
    usrp->set_rx_gain(std::stod(a["--gain"]));
    usrp->set_rx_bandwidth(7e6);
    usrp->set_rx_antenna("TX/RX");
    printf("master clock %.1f Hz, rx rate %.1f Hz\n", usrp->get_master_clock_rate(), usrp->get_rx_rate());

    auto regs = usrp->get_user_settings_iface(0);
    regs->poke32(0, 0);                                  // receiver off (held in reset)

    uhd::stream_args_t sa("sc16", "sc16");
    sa.args["spp"] = raw ? "2000" : "329";               // 329 words = 7 TS packets
    auto rx = usrp->get_rx_stream(sa);
    std::vector<int16_t> buf(2 * rx->get_max_num_samps());
    uhd::stream_cmd_t cmd(uhd::stream_cmd_t::STREAM_MODE_START_CONTINUOUS);
    cmd.stream_now = true;
    rx->issue_stream_cmd(cmd);
    if (!raw) regs->poke32(0, 1);

    FILE* out = a.count("--ts") ? fopen(a["--ts"].c_str(), "wb") : raw ? fopen(a["--raw"].c_str(), "wb") : nullptr;
    int sock = socket(AF_INET, SOCK_DGRAM, 0);
    sockaddr_in dst{}; dst.sin_family = AF_INET; dst.sin_port = htons(std::stoi(a["--port"]));
    inet_pton(AF_INET, "127.0.0.1", &dst.sin_addr);
    std::signal(SIGINT, [](int) { stop = 1; });
    std::signal(SIGTERM, [](int) { stop = 1; });

    std::vector<uint8_t> ts;
    bool synced = false;
    unsigned long long bytes = 0, resync = 0, overflows = 0;
    auto t0 = std::chrono::steady_clock::now(), tstat = t0;
    const double secs = std::stod(a["--secs"]);
    uhd::rx_metadata_t md;
    while (!stop) {
        const size_t n = rx->recv(buf.data(), buf.size() / 2, md, 0.5);
        const auto now = std::chrono::steady_clock::now();
        if (md.error_code == uhd::rx_metadata_t::ERROR_CODE_OVERFLOW) overflows++;
        if (n) {
            const uint8_t* p = reinterpret_cast<const uint8_t*>(buf.data());
            if (raw) { fwrite(p, 4, n, out); bytes += 4 * n; }
            else ts.insert(ts.end(), p, p + 4 * n);
        }
        while (!raw) {
            if (!synced) {                               // find five 0x47 spaced 188 apart
                size_t i = 0;
                for (; i + 188 * 4 < ts.size(); i++)
                    if (ts[i] == 0x47 && ts[i + 188] == 0x47 && ts[i + 376] == 0x47 && ts[i + 564] == 0x47 && ts[i + 752] == 0x47) break;
                ts.erase(ts.begin(), ts.begin() + i);
                if (ts.size() <= 188 * 4) break;
                synced = true;
            }
            if (ts.size() < 1316) break;
            bool ok = true;
            for (int k = 0; k < 7; k++) ok &= ts[k * 188] == 0x47;
            if (!ok) { synced = false; resync++; ts.erase(ts.begin()); continue; }
            sendto(sock, ts.data(), 1316, 0, reinterpret_cast<sockaddr*>(&dst), sizeof(dst));
            if (out) fwrite(ts.data(), 1, 1316, out);
            bytes += 1316;
            ts.erase(ts.begin(), ts.begin() + 1316);
        }
        const double el = std::chrono::duration<double>(now - t0).count();
        if (std::chrono::duration<double>(now - tstat).count() >= 1.0) {
            tstat = now;
            const uint64_t s = regs->peek64(8);
            if (raw) printf("%5.1f s  %llu bytes, overflows %llu\n", el, bytes, overflows);
            else printf("%5.1f s  %.2f MB, resync %llu, overflows %llu | fpga: %s%s packets %llu bad %llu restarts %llu dropped %llu%s\n",
                        el, bytes / 1e6, resync, overflows, (s >> 48) & 1 ? "seg-lock " : "no-seg ", (s >> 49) & 1 ? "field " : "no-field ",
                        (unsigned long long)(s & 0xffffff), (unsigned long long)((s >> 24) & 0xffff),
                        (unsigned long long)((s >> 40) & 0xff), (unsigned long long)((s >> 50) & 0x3f),
                        (s >> 56) == 0xA7 ? "" : "  (status register not responding)");
            fflush(stdout);
        }
        if (secs > 0 && el >= secs) break;
    }
    // receiver off first: the radio only acts on STOP when a sample strobe arrives, and with no transport
    // stream there would be none. Turning the receiver off hands the strobe back to the normal DDC.
    regs->poke32(0, 0);
    rx->issue_stream_cmd(uhd::stream_cmd_t(uhd::stream_cmd_t::STREAM_MODE_STOP_CONTINUOUS));
    for (int i = 0; i < 20 && rx->recv(buf.data(), buf.size() / 2, md, 0.1); i++) {}
    if (out) fclose(out);
    close(sock);
    return 0;
}
