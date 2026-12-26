#version 450

// Depth prepass fragment stage: the pipeline writes depth only, so there is no output and no
// colour attachment. The PBR vertex shader supplies the position.
void main() {
}
