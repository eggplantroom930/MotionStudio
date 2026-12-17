using System;
using System.IO;
using UnityEditor;
using UnityEditor.SceneManagement;
using UnityEngine;
using VRC.Core;
using VRC.SDKBase;
using VRC.SDKBase.Editor;

public static class CiSmokeWorld
{
    public static void Create()
    {
        try
        {
            const string scenePath = "Assets/CiSmoke.unity";
            var scene = EditorSceneManager.NewScene(NewSceneSetup.EmptyScene, NewSceneMode.Single);
            var prefab = AssetDatabase.LoadAssetAtPath<GameObject>(
                "Packages/com.vrchat.worlds/Samples/UdonExampleScene/Prefabs/VRCWorld.prefab");
            if (prefab == null)
                throw new InvalidOperationException("The Worlds SDK VRCWorld prefab is missing.");

            var world = (GameObject)PrefabUtility.InstantiatePrefab(prefab);
            var descriptor = world.GetComponent<VRC_SceneDescriptor>();
            if (descriptor == null)
                throw new InvalidOperationException("VRCWorld has no scene descriptor.");
            var spawn = new GameObject("Spawn");
            spawn.transform.position = new Vector3(0, 0.2f, 0);
            descriptor.spawns = new[] { spawn.transform };
            var pipeline = world.GetComponent<PipelineManager>() ?? world.AddComponent<PipelineManager>();
            pipeline.blueprintId = "";

            var floor = GameObject.CreatePrimitive(PrimitiveType.Cube);
            floor.name = "Floor";
            floor.transform.localScale = new Vector3(12, 1, 12);
            floor.transform.position = new Vector3(0, -0.5f, 0);
            var light = new GameObject("Sun").AddComponent<Light>();
            light.type = LightType.Directional;
            light.transform.rotation = Quaternion.Euler(45, -30, 0);

            if (!UpdateLayers.AreLayersSetup())
                UpdateLayers.SetupEditorLayers();
            if (!UpdateLayers.IsCollisionLayerMatrixSetup())
                UpdateLayers.SetupCollisionLayerMatrix();

            if (!EditorSceneManager.SaveScene(scene, scenePath))
                throw new IOException("Could not save the smoke test scene.");
            EditorBuildSettings.scenes = new[] { new EditorBuildSettingsScene(scenePath, true) };
            AssetDatabase.SaveAssets();

            var image = new Texture2D(800, 600, TextureFormat.RGB24, false);
            var pixels = new Color32[800 * 600];
            for (int y = 0; y < 600; y++)
            {
                for (int x = 0; x < 800; x++)
                {
                    bool floorPixel = y > 110 && y < 340 && x > 100 + y / 2 && x < 700 - y / 2;
                    pixels[y * 800 + x] = floorPixel
                        ? new Color32(128, 201, 191, 255)
                        : new Color32(34, 59, 91, 255);
                }
            }
            File.WriteAllBytes(Environment.GetEnvironmentVariable("CI_SMOKE_THUMBNAIL"), image.EncodeToPNG());
            Debug.Log("CI smoke scene created.");
            EditorApplication.Exit(0);
        }
        catch (Exception error)
        {
            Debug.LogException(error);
            EditorApplication.Exit(1);
        }
    }
}
