class mymonitor {
  inherit Filesystem.Monitor.basic;

  void file_created(mixed ... args) {
    werror("file_created: %O\n", args);
  } 
}

object monitor;

int main() {
call_out(setup, 1.0);
monitor = mymonitor();
monitor->monitor("/Users/hww3", 0);
monitor->set_nonblocking();
monitor->set_backend(0);

return -1;
}

void setup() {
  call_out(creat_file, 0.1);
  return 0;
}

void creat_file() {
  // Touch a file from another thread while we block
   werror("touching file\n");
   Process.create_process(({"touch", "/Users/hww3/test_" + getpid()}), ([]))->wait();
   werror("created file\n");
}

