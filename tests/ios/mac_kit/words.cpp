// C++ of a game: what it shares with the C++ library is laid out one way on Intel and another on Apple silicon
#include <fstream>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>
struct Unit { virtual ~Unit() {} virtual std::string name() const = 0; };
struct Tank : Unit { std::string name() const override { return "a tank with a name too long for a short string"; } };
extern "C" int words(const char *folder) {
    std::map<std::string, std::vector<int>> all;
    for (int i = 0; i < 40; i++) all[std::to_string(i % 4)].push_back(i);
    std::ostringstream s; s << all["3"].back() << ' ' << 2.5 << ' ' << std::string("short");
    if (s.str() != "39 2.5 short") return 1;
    std::unique_ptr<Unit> u(new Tank);
    if (u->name().size() != 46 || !dynamic_cast<Tank *>(u.get())) return 2;
    try { (void)std::string("x").at(5); return 3; } catch (const std::out_of_range &) {}
    try { throw std::runtime_error(u->name()); } catch (const std::exception &e) { if (u->name() != e.what()) return 4; }
    std::string file = std::string(folder) + "/words.txt", line;
    { std::ofstream(file) << "first line\nsecond\n"; }
    std::ifstream in(file); std::getline(in, line);
    if (line != "first line") return 5;
    std::mutex m; int n = 0;
    std::vector<std::thread> t;
    for (int i = 0; i < 4; i++) t.emplace_back([&] { for (int k = 0; k < 1000; k++) { std::lock_guard<std::mutex> l(m); n++; } });
    for (auto &x : t) x.join();
    return n == 4000 ? 0 : 6;
}
