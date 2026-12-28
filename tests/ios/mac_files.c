// Says whether the large file is there, which stays in the zip (mac_files.sh).
#define I __declspec(dllimport)
I void *GetStdHandle(unsigned); I int WriteFile(void *, const void *, unsigned, unsigned *, void *); I void Sleep(unsigned);
I void *CreateFileA(const char *, unsigned, unsigned, void *, unsigned, unsigned, void *); I int ReadFile(void *, void *, unsigned, unsigned *, void *);
I unsigned SetFilePointer(void *, int, int *, unsigned);
void entry(void); void (*moved)(void) = entry;       // an address in its data, so that the program can move
void entry(void) {
    char say[] = "probe: large ..... ....\n"; unsigned n;
    void *f = CreateFileA("large.bin", 0x80000000u, 1, 0, 3, 0, 0);
    ReadFile(f, say + 13, 5, &n, 0);
    SetFilePointer(f, -4, 0, 2); ReadFile(f, say + 19, 4, &n, 0);
    WriteFile(GetStdHandle(-12u), say, sizeof say - 1, &n, 0);
    for (;;) Sleep(1000);
}
