{ config, ... }: {
  keyPath = config.age.secrets.ssh-host-key.path;
  dbPath = config.age.secrets.postgres-password.path;
  machine = "build01";
}
