shader_type spatial;
// 2.7.0: «фольга» на картах ★★ и ★★★ — редкая мягкая полоса блика проходит по карте и лёгкий отлив по краю.
// Без свечения: обычное смешивание с низкой прозрачностью, ничего не «горит».
render_mode unshaded, blend_mix, depth_draw_never, cull_back, shadows_disabled, fog_disabled;

uniform sampler2D mask : source_color, filter_linear_mipmap;
uniform vec3 tint : source_color = vec3(1.0, 0.97, 0.9);
uniform float strength = 0.12;
uniform float phase = 0.0;

void fragment() {
	float a = step(0.5, texture(mask, UV).a);
	float d = UV.x * 0.75 + (1.0 - UV.y) * 0.65;
	// полоса проходит за ~2 с, потом пауза ~6 с
	float t = fract(TIME * 0.125 + phase) * 4.0 - 1.0;
	float band = smoothstep(0.18, 0.0, abs(d - t));
	float rim = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);
	ALBEDO = tint;
	ALPHA = a * clamp(band * strength + rim * strength * 0.6, 0.0, 0.5);
}
