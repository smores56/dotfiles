-- The only maki config that differs by machine: the personal lane reaches
-- Neuralwatt and nothing else.
return {
  default_model = "neuralwatt/deepseek-v4.1-flash",
  allowed_models = { "neuralwatt/*" },
}
